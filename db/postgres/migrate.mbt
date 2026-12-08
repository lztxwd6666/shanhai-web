///|
/// Schema migrations for PostgreSQL.
///
/// Same rules as `db.migrate`: ordered by version, one transaction per step,
/// SHA-256 checksum per applied step, and a refusal to re-run changed SQL.
/// Statements are split with the PostgreSQL-aware splitter, so a migration
/// file may hold several statements while still executing them one at a time.
pub async fn migrate(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
  create_table~ : Bool = true,
) -> Array[@db.Applied] raise PgError {
  guard @db.is_valid_identifier(table) else {
    raise Invalid("migration table is not a plain identifier: " + table)
  }
  let ordered = @db.order(migrations) catch {
    e => raise Invalid(@db.MigrationError::to_string(e))
  }
  if create_table {
    ignore(
      conn.execute(
        "CREATE TABLE IF NOT EXISTS " +
        table +
        " (version BIGINT PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL DEFAULT '', applied_at BIGINT NOT NULL)",
      ),
    )
  }
  let rows = conn.query_rows("SELECT version, checksum FROM " + table, [])
  let applied : Array[(Int64, String)] = []
  for row in rows {
    let version = match row.get("version") {
      Some(value) =>
        match value.as_int() {
          Some(v) => v
          None => raise Decode("schema_migrations.version did not decode")
        }
      None => raise Decode("schema_migrations.version missing")
    }
    let checksum = match row.get("checksum") {
      Some(value) =>
        match value.as_text() {
          Some(t) => t
          None => ""
        }
      None => ""
    }
    applied.push((version, checksum))
  }
  let results = []
  for migration in ordered {
    let checksum = @db.checksum_of(migration.sql())
    let mut recorded : String? = None
    for entry in applied {
      if entry.0 == migration.version() {
        recorded = Some(entry.1)
      }
    }
    match recorded {
      Some(existing) => {
        if existing != "" && existing != checksum {
          raise Invalid(
            "migration " + migration.version().to_string() + " was modified",
          )
        }
        if existing == "" {
          ignore(
            conn.execute_params(
              "UPDATE " + table + " SET checksum = $1 WHERE version = $2",
              [Text(checksum), Int(migration.version())],
            ),
          )
        }
        results.push(@db.Applied::{
          version: migration.version(),
          name: migration.name(),
          applied: false,
        })
      }
      None => {
        let statements = split_statements(migration.sql())
        conn.transaction(async fn(c) {
          for statement in statements {
            ignore(c.execute(statement))
          }
          ignore(
            c.execute_params(
              "INSERT INTO " +
              table +
              " (version, name, checksum, applied_at) VALUES ($1, $2, $3, $4)",
              [
                Int(migration.version()),
                Text(migration.name()),
                Text(checksum),
                Int(@util.now_millis()),
              ],
            ),
          )
        }) catch {
          e => raise Invalid("migration failed: " + e.to_string())
        }
        results.push(@db.Applied::{
          version: migration.version(),
          name: migration.name(),
          applied: true,
        })
      }
    }
  }
  results
}
