///|
/// Apply migrations in version order. On an idle READ COMMITTED connection,
/// each step locks, rechecks its checksum and commits independently. Inside
/// a caller-owned transaction, savepoints do not commit or refresh a fixed
/// snapshot. Each migration may contain several PostgreSQL statements.
/// Server errors from a step or its ledger write retain their SQLSTATE.
pub async fn migrate(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
  create_table~ : Bool = true,
) -> Array[@db.Applied] raise PgError {
  let ordered = migration_plan(table, migrations)
  if create_table || ordered.is_empty() {
    with_migration_lock(conn, async fn(c) {
      if create_table {
        ignore(
          c.execute(
            "CREATE TABLE IF NOT EXISTS " +
            table +
            " (version BIGINT PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL DEFAULT '', applied_at BIGINT NOT NULL)",
          ),
        )
      }
      // An empty run still checks that a caller-provided ledger exists.
      if ordered.is_empty() {
        ignore(c.execute("SELECT version, checksum FROM " + table + " LIMIT 0"))
      }
    })
  }
  let results = []
  for migration in ordered {
    let checksum = @db.checksum_of(migration.sql())
    let applied = with_migration_lock(conn, async fn(c) {
      apply_migration(c, table, migration, checksum)
    })
    results.push(@db.Applied::{
      version: migration.version(),
      name: migration.name(),
      applied,
    })
  }
  results
}

///|
/// The bigint key spells SHANMIGR. Use one key per database so differently
/// qualified names for the same table cannot take different locks. Acquire
/// it in a separate statement: READ COMMITTED refreshes the next snapshot
/// after a competing runner commits.
async fn[T] with_migration_lock(
  conn : Conn,
  body : async (Conn) -> T,
) -> T raise PgError {
  conn.transaction(async fn(c) {
    ignore(
      c.execute_params("SELECT pg_catalog.pg_advisory_xact_lock($1::bigint)", [
        Int(0x5348414E4D494752L),
      ]),
    )
    body(c)
  }) catch {
    PgError::_ as e => raise e
    e => raise Invalid("migration failed: " + e.to_string())
  }
}

///|
async fn apply_migration(
  conn : Conn,
  table : String,
  migration : @db.Migration,
  checksum : String,
) -> Bool raise PgError {
  let version = migration.version()
  let rows = conn.query_params(
    "SELECT checksum FROM " + table + " WHERE version = $1 LIMIT 2",
    [Int(version)],
  )
  if rows.is_empty() {
    let inserted = run_and_record(conn, table, migration, checksum)
    guard inserted == 1 else { raise Invalid("migration was not recorded") }
    return true
  }
  guard rows.length() == 1 && rows[0].length() == 1 else {
    raise Decode("expected one migration checksum per version")
  }
  let existing = rows[0][0].unwrap_or("")
  if existing == "" {
    let changed = conn.execute_params(
      "UPDATE " + table + " SET checksum = $1 WHERE version = $2",
      [Text(checksum), Int(version)],
    )
    guard changed == 1 else {
      raise Invalid("migration checksum was not recorded")
    }
  } else if existing != checksum {
    raise Invalid("migration " + version.to_string() + " was modified")
  }
  false
}

///|
async fn run_and_record(
  conn : Conn,
  table : String,
  migration : @db.Migration,
  checksum : String,
) -> Int32 raise PgError {
  let sql = migration.sql()
  // The ledger hashes the original text; strip only the leading file marker
  // from the SQL handed to the server.
  let executable = match sql.strip_prefix("\u{feff}") {
    Some(body) => body.to_owned()
    None => sql
  }
  for statement in split_statements(executable) {
    ignore(conn.execute(statement))
  }
  conn.execute_params(
    "INSERT INTO " +
    table +
    " (version, name, checksum, applied_at) VALUES ($1, $2, $3, $4)",
    [
      Int(migration.version()),
      Text(migration.name()),
      Text(checksum),
      Int(@util.now_millis()),
    ],
  )
}

///|
/// Validate the table and snapshot the ordered steps before the first query.
fn migration_plan(
  table : String,
  migrations : Array[@db.Migration],
) -> Array[@db.Migration] raise PgError {
  guard @db.is_valid_identifier(table) else {
    raise Invalid("migration table is not a plain identifier: " + table)
  }
  @db.order(migrations) catch {
    e => raise Invalid(@db.MigrationError::to_string(e))
  }
}

///|
/// Inspect an existing PostgreSQL ledger with a single ordered SELECT.
/// No migration lock, setup, schema changes or checksum backfill.
pub async fn migration_status(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
) -> Array[@db.MigrationStatus] raise PgError {
  let ordered = migration_plan(table, migrations)
  let rows = conn.query_rows(
    "SELECT version, name, checksum FROM " + table + " ORDER BY version",
    [],
  )
  @db.MigrationStatus::from_rows(ordered, rows) catch {
    e => raise Decode(e.to_string())
  }
}

///|
/// Read an existing ledger and return its verified pending suffix.
/// This issues the same single ordered SELECT as migration_status, without
/// a migration lock, setup, backfill, or migration execution. Raises PgError
/// on a read failure and MigrationForwardPreviewError on an untrusted plan.
pub async fn migration_forward_preview(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
) -> Array[@db.MigrationStatus] {
  @db.MigrationStatus::verified_pending_suffix(
    migration_status(conn, migrations, table~),
  )
}
