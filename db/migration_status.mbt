///|
/// How a supplied migration compares to the ledger at one point in time.
#derive(Eq, Debug)
pub(all) enum MigrationState {
  /// Supplied locally, with no recorded version.
  Pending
  /// Applied with the same exact SQL checksum.
  Verified
  /// Applied with a different SQL checksum.
  Changed
  /// Applied without a usable checksum (NULL or empty).
  Unverified
  /// Recorded but absent from the supplied plan.
  Unknown
}

///|
/// One version in a migration report. The local label wins when available.
#derive(Eq, Debug)
pub(all) struct MigrationStatus {
  version : Int64
  name : String
  state : MigrationState
}

///|
/// Inspect an existing SQLite migration ledger with one read. Nothing is
/// created, applied or backfilled. A pre-checksum ledger is an error.
pub fn migration_status(
  conn : Conn,
  migrations : Array[Migration],
) -> Array[MigrationStatus] raise MigrationError {
  let ordered = order(migrations)
  let rows = read_migration_ledger(conn) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  MigrationStatus::from_rows(ordered, rows)
}

///|
fn read_migration_ledger(conn : Conn) -> Array[Row] raise DbError {
  let stmt = conn.prepare(
    "SELECT version, name, checksum FROM main.schema_migrations ORDER BY version",
  )
  defer stmt.finalize()
  stmt.all([])
}

///|
/// Compare the output of order with ledger rows (version, name, checksum)
/// in ascending version order. No database operations are performed.
pub fn MigrationStatus::from_rows(
  ordered : Array[Migration],
  rows : Array[Row],
) -> Array[MigrationStatus] raise MigrationError {
  for i in 1..<ordered.length() {
    guard ordered[i - 1].version < ordered[i].version else {
      raise MigrationError::Db("expected distinct steps in ascending order")
    }
  }
  let report = []
  let mut i = 0
  let mut previous : Int64? = None
  for row in rows {
    let (version, name, checksum) = status_record(row)
    if previous is Some(last) && version <= last {
      raise MigrationError::Db(
        "expected distinct ledger versions in ascending order",
      )
    }
    previous = Some(version)
    while i < ordered.length() && ordered[i].version < version {
      report.push(pending_status(ordered[i]))
      i = i + 1
    }
    if i < ordered.length() && ordered[i].version == version {
      let step = ordered[i]
      let state = if checksum == "" {
        Unverified
      } else if checksum == checksum_of(step.sql) {
        Verified
      } else {
        Changed
      }
      report.push({ version, name: step.name, state, })
      i = i + 1
    } else {
      report.push({ version, name, state: Unknown, })
    }
  }
  while i < ordered.length() {
    report.push(pending_status(ordered[i]))
    i = i + 1
  }
  report
}

///|
fn pending_status(step : Migration) -> MigrationStatus {
  { version: step.version, name: step.name, state: Pending, }
}

///|
/// Read fixed result positions so legacy column casing does not matter.
/// Like both runners, treat an old NULL checksum as an empty one.
fn status_record(row : Row) -> (Int64, String, String) raise MigrationError {
  guard row.length() == 3 &&
    row.at(0) is Some(Integer(version)) &&
    row.at(1) is Some(Text(name)) else {
    raise MigrationError::Db("expected a migration version, name and checksum")
  }
  match row.at(2) {
    Some(Text(checksum)) => (version, name, checksum)
    Some(Null) => (version, name, "")
    _ => raise MigrationError::Db("migration checksum is not text")
  }
}
