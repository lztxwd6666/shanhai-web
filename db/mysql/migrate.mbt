///|
/// Validate the migration table and snapshot ordered steps before querying.
fn migration_plan(
  table : String,
  migrations : Array[@db.Migration],
) -> Array[@db.Migration] raise {
  guard @db.is_valid_identifier(table) else {
    raise mysqlish_invalid(
      "migration table is not a plain identifier: " + table,
    )
  }
  @db.order(migrations)
}

///|
fn mysqlish_invalid(message : String) -> MysqlError {
  MysqlError::Query(message)
}

///|
fn read_ledger_rows(conn : Conn, table : String) -> Array[@db.Row] raise {
  conn.query_rows_typed(
    "SELECT version, name, checksum FROM " + table + " ORDER BY version",
    [],
    ["version", "name", "checksum"],
    [Int, Text, Text],
  )
}

///|
/// Inspect an existing MySQL/MariaDB migration ledger with one ordered SELECT.
/// No migration lock, setup, schema change or checksum backfill occurs.
pub fn migration_status(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
) -> Array[@db.MigrationStatus] raise {
  let ordered = migration_plan(table, migrations)
  let rows = read_ledger_rows(conn, table)
  @db.MigrationStatus::from_rows(ordered, rows)
}

///|
/// Read an existing ledger and return its verified pending suffix using the
/// shared ordering, checksum and snapshot checks. Read-only; the MySQL
/// migration execution runner and CLI copy/rehearsal remain explicit gaps in
/// the capability matrix.
pub fn migration_forward_preview(
  conn : Conn,
  migrations : Array[@db.Migration],
  table~ : String = "schema_migrations",
) -> Array[@db.MigrationStatus] raise {
  @db.MigrationStatus::verified_pending_suffix(
    migration_status(conn, migrations, table~),
  )
}
