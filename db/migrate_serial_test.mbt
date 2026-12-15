///|
/// A trigger publishes version 2 when version 1 is recorded. This gives
/// the next step the same observable state as a competing writer that won
/// the lock between commits, without depending on thread scheduling.
test "SQLite migrations recheck each version after taking the writer lock" {
  let conn = Conn::memory()
  defer conn.close()
  ignore(run(conn, []))
  conn.exec(
    "CREATE TABLE notes (id INTEGER PRIMARY KEY); " +
    "CREATE TRIGGER publish_next AFTER INSERT ON schema_migrations WHEN NEW.version = 1 BEGIN " +
    "INSERT INTO notes VALUES (2); " +
    "INSERT INTO schema_migrations(version, name, checksum, applied_at) VALUES (2, 'second', '', 0); END",
  )
  let steps = [
    Migration::new(version=1L, name="first", sql="INSERT INTO notes VALUES (1)"),
    Migration::new(
      version=2L,
      name="second",
      sql="INSERT INTO notes VALUES (2)",
    ),
  ]
  let result = run(conn, steps)
  assert_eq(result.map(step => step.applied), [true, false])
  let stmt = conn.prepare(
    "SELECT checksum FROM schema_migrations WHERE version = ?",
  )
  defer stmt.finalize()
  guard stmt.first([Integer(2L)]) is Some(row) else {
    fail("missing second version")
  }
  assert_eq(row_text(row, "checksum"), Some(checksum_of(steps[1].sql())))
}

///|
test "a newly observed SQLite checksum mismatch is Modified, not replayed SQL" {
  let conn = Conn::memory()
  defer conn.close()
  ignore(run(conn, []))
  conn.exec(
    "CREATE TRIGGER publish_next AFTER INSERT ON schema_migrations WHEN NEW.version = 1 BEGIN " +
    "INSERT INTO schema_migrations(version, name, checksum, applied_at) VALUES (2, 'second', NEW.checksum, 0); END",
  )
  let first = Migration::new(
    version=1L,
    name="first",
    sql="CREATE TABLE notes (id INTEGER)",
  )
  let second = Migration::new(
    version=2L,
    name="second",
    sql="INSERT INTO notes VALUES (2)",
  )
  let modified = try {
    ignore(run(conn, [first, second]))
    false
  } catch {
    MigrationError::Modified(version=2L) => true
    _ => false
  }
  assert_true(modified)
  assert_false(run(conn, [first])[0].applied)
  let stmt = conn.prepare("SELECT id FROM notes")
  defer stmt.finalize()
  assert_eq(stmt.all([]).length(), 0)
}

///|
test "a legacy SQLite ledger upgrades in place and backfills the exact version" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT, applied_at INTEGER); " +
    "INSERT INTO schema_migrations VALUES (9007199254740993, 'old', 0); " +
    "CREATE TABLE notes (id INTEGER)",
  )
  let step = Migration::new(
    version=9007199254740993L,
    name="old",
    sql="CREATE TABLE notes (id INTEGER)",
  )
  assert_false(run(conn, [step])[0].applied)
  let stmt = conn.prepare("SELECT checksum FROM schema_migrations")
  defer stmt.finalize()
  guard stmt.first([]) is Some(row) else { fail("missing legacy record") }
  assert_eq(row_text(row, "checksum"), Some(checksum_of(step.sql())))
}

///|
test "an ignored ledger insert cannot leave unrecorded schema changes" {
  let conn = Conn::memory()
  defer conn.close()
  ignore(run(conn, []))
  conn.exec(
    "CREATE TRIGGER skip_record BEFORE INSERT ON schema_migrations BEGIN SELECT RAISE(IGNORE); END",
  )
  let step = Migration::new(
    version=1L,
    name="create",
    sql="CREATE TABLE notes (id INTEGER)",
  )
  let failed = try {
    ignore(run(conn, [step]))
    false
  } catch {
    MigrationError::Failed(version=1L, ..) => true
    _ => false
  }
  assert_true(failed)
  conn.exec("DROP TRIGGER skip_record")
  assert_true(run(conn, [step])[0].applied)
}

///|
test "SQLite checksum backfill must update a row and never replace invalid bytes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT, applied_at INTEGER, CHECKSUM TEXT); " +
    "INSERT INTO schema_migrations VALUES (1, 'old', 0, NULL); " +
    "CREATE TRIGGER skip_backfill BEFORE UPDATE ON schema_migrations BEGIN SELECT RAISE(IGNORE); END",
  )
  let step = Migration::new(version=1L, name="old", sql="SELECT 1")
  for scenario in ["ignored", "malformed"] {
    if scenario == "malformed" {
      conn.exec(
        "DROP TRIGGER skip_backfill; UPDATE schema_migrations SET checksum = X'01'",
      )
    }
    let failed = try {
      ignore(run(conn, [step]))
      false
    } catch {
      MigrationError::Db(_) => true
      _ => false
    }
    assert_true(failed, msg=scenario)
  }
  let stmt = conn.prepare("SELECT checksum FROM schema_migrations")
  defer stmt.finalize()
  guard stmt.first([]) is Some(row) else { fail("missing legacy record") }
  assert_eq(row.at(0), Some(Blob(b"\x01")))
}
