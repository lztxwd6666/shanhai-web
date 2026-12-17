///|
test "SQLite forward preview verifies an actual ledger without changing it" {
  let conn = Conn::memory()
  defer conn.close()
  let previous = Migration::new(version=2L, name="previous", sql="SELECT 2")
  let applied = Migration::new(version=5L, name="applied", sql="SELECT 5")
  let pending = Migration::new(version=8L, name="pending", sql="SELECT 8")
  conn.exec(
    "CREATE TABLE schema_migrations (version INTEGER, name TEXT, checksum TEXT)",
  )
  let insert = conn.prepare("INSERT INTO schema_migrations VALUES (?, ?, ?)")
  defer insert.finalize()
  let checksum = migration_manifest([applied])[0].checksum
  ignore(
    insert.execute([
      Value::Integer(5L),
      Value::Text("applied"),
      Value::Text(checksum),
    ]),
  )
  conn.exec("PRAGMA query_only = ON")
  let result = conn.migration_forward_preview([pending, applied])
  assert_eq(result.map(step => (step.version, step.state)), [
    (8L, MigrationState::Pending),
  ])
  let gap = try {
    ignore(conn.migration_forward_preview([pending, previous, applied]))
    false
  } catch {
    MigrationForwardPreviewError::AppliedAfterPending(
      version=5L,
      first_pending=2L,
    ) => true
    e => raise e
  }
  assert_true(gap)
  let recorded = conn.prepare("SELECT version, checksum FROM schema_migrations")
  defer recorded.finalize()
  assert_eq(recorded.all([]).map(row => row.values()), [
    [Value::Integer(5L), Value::Text(checksum)],
  ])
}

///|
test "SQLite forward preview does not initialize a missing ledger" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("PRAGMA query_only = ON")
  let failed = try {
    ignore(conn.migration_forward_preview([]))
    false
  } catch {
    MigrationError::Db(_) => true
    e => raise e
  }
  assert_true(failed)
  let recorded = conn.prepare("SELECT name FROM sqlite_schema WHERE name = ?")
  defer recorded.finalize()
  assert_eq(recorded.all([Value::Text("schema_migrations")]).length(), 0)
}
