///|
/// Migration checksum tests.

///|
test "an edited applied migration is rejected" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let original = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x)"),
  ]
  ignore(@db.run(conn, original) catch { _ => fail("first run") })
  let edited = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x, y)"),
  ]
  let rejected = try {
    ignore(@db.run(conn, edited))
    false
  } catch {
    @db.MigrationError::Modified(version~) => version == 1L
    _ => false
  }
  assert_true(rejected)
}

///|
test "an unchanged applied migration still verifies" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let migrations = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x)"),
  ]
  ignore(@db.run(conn, migrations) catch { _ => fail("first") })
  let second = @db.run(conn, migrations) catch { _ => fail("second") }
  assert_eq(second.length(), 1)
  assert_eq(second[0].applied, false)
}

///|
test "a failed migration reports the database error, not its name" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let bad = [
    @db.Migration::new(version=1L, name="bad-sql", sql="THIS IS NOT SQL"),
  ]
  let msg = try {
    ignore(@db.run(conn, bad))
    "no error"
  } catch {
    @db.MigrationError::Failed(version~, message~) => {
      assert_eq(version, 1L)
      message
    }
    _ => "wrong error"
  }
  assert_true(msg.contains("syntax") || msg.contains("near"), msg~)
}

///|
test "SQLite migration runner refuses ambiguous legacy ledger versions" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE schema_migrations (version INTEGER, name TEXT, checksum TEXT, applied_at INTEGER)",
  )
  let first = @db.Migration::new(version=1L, name="first", sql="SELECT 1")
  let later = @db.Migration::new(
    version=2L,
    name="later",
    sql="CREATE TABLE release_notes (id INTEGER)",
  )
  let original = @db.checksum_of(first.sql())
  let different = @db.checksum_of("SELECT 2")
  let record = conn.prepare("INSERT INTO schema_migrations VALUES (1, ?, ?, 0)")
  defer record.finalize()
  record.execute([@db.Text("first"), @db.Text(original)])
  record.execute([@db.Text("imported duplicate"), @db.Text(different)])

  let error = try {
    ignore(@db.run(conn, [first, later]))
    "no error"
  } catch {
    @db.MigrationError::Db(message) => message
    e => raise e
  }
  let lookup = conn.prepare(
    "SELECT version, checksum FROM schema_migrations ORDER BY version, rowid",
  )
  defer lookup.finalize()
  let stored = lookup.all([]).map(row => (row.at(0), row.at(1)))
  let schema = conn.prepare("SELECT name FROM sqlite_master WHERE name = ?")
  defer schema.finalize()
  let advanced = schema.first([@db.Text("release_notes")]) is Some(_)
  assert_eq(
    (error, advanced),
    ("decode: duplicate migration ledger version: 1", false),
  )
  assert_eq(stored, [
    (Some(@db.Integer(1L)), Some(@db.Text(original))),
    (Some(@db.Integer(1L)), Some(@db.Text(different))),
  ])

  conn.exec("DELETE FROM schema_migrations WHERE name = 'imported duplicate'")
  let resumed = @db.run(conn, [first, later])
  assert_eq(resumed.map(step => (step.version, step.applied)), [
    (1L, false),
    (2L, true),
  ])
  assert_true(schema.first([@db.Text("release_notes")]) is Some(_))
}
