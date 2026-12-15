///|
test "migration status reads a sorted union without applying SQL or backfilling legacy rows" {
  let conn = Conn::memory()
  defer conn.close()
  let original = Migration::new(version=4L, name="old", sql="SELECT 4")
  let large = 9007199254740993L
  ignore(
    run(conn, [
      original,
      Migration::new(version=large, name="old label", sql="SELECT 5"),
    ]),
  )
  conn.exec(
    "INSERT INTO schema_migrations (version, name, applied_at) VALUES (2, 'retired', 0), (3, 'legacy', 0); PRAGMA query_only = ON",
  )
  let plan = [
    Migration::new(version=large, name="renamed", sql="SELECT 5"),
    Migration::new(version=3L, name="legacy", sql="SELECT 3"),
    Migration::new(
      version=large + 1L,
      name="later",
      sql="CREATE TABLE later (id int)",
    ),
    Migration::new(version=1L, name="earlier", sql="SELECT 1"),
    Migration::new(version=4L, name="edited", sql="SELECT 4 "),
  ]
  let report = migration_status(conn, plan)
  assert_eq(report.map(s => (s.version, s.name, s.state)), [
    (1L, "earlier", @db.Pending),
    (2L, "retired", @db.Unknown),
    (3L, "legacy", @db.Unverified),
    (4L, "edited", @db.Changed),
    (large, "renamed", @db.Verified),
    (large + 1L, "later", @db.Pending),
  ])
  assert_eq(plan[0].version(), large)
  let stmt = conn.prepare(
    "SELECT checksum FROM schema_migrations WHERE version = 3",
  )
  defer stmt.finalize()
  assert_eq(stmt.all([]).map(row => row.at(0)), [Some(@db.Text(""))])
  assert_eq(
    migration_status(conn, []).map(s => s.state),
    Array::make(4, @db.Unknown),
  )
}

///|
fn expect_status_db_error(conn : Conn) -> Unit raise {
  let rejected = try {
    ignore(migration_status(conn, []))
    false
  } catch {
    MigrationError::Db(_) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "status requires an existing checksum column and a unique well-typed ledger" {
  let conn = Conn::memory()
  defer conn.close()
  expect_status_db_error(conn)
  conn.exec("CREATE TABLE schema_migrations (version, name)")
  expect_status_db_error(conn)
  conn.exec("ALTER TABLE schema_migrations ADD COLUMN checksum")
  assert_true(migration_status(conn, []).is_empty())
  let stmt = conn.prepare("INSERT INTO schema_migrations VALUES (?, ?, ?)")
  defer stmt.finalize()
  let valid = [@db.Integer(1L), @db.Text("a"), @db.Text("")]
  for
    group in [
      [valid, valid],
      [[@db.Text("1"), valid[1], valid[2]]],
      [[valid[0], @db.Null, valid[2]]],
      [[valid[0], valid[1], @db.Blob(b"z")]],
    ] {
    for values in group {
      stmt.execute(values)
    }
    expect_status_db_error(conn)
    conn.exec("DELETE FROM schema_migrations")
  }
  conn.exec("INSERT INTO schema_migrations VALUES (1,'a',NULL)")
  let step = Migration::new(version=1L, name="a", sql="SELECT 1")
  assert_eq(migration_status(conn, [step])[0].state, @db.Unverified)
}

///|
test "migration status rejects duplicate supplied versions before opening the ledger" {
  let conn = Conn::memory()
  conn.close()
  let step = Migration::new(version=1L, name="a", sql="SELECT 1")
  let duplicate = try {
    ignore(migration_status(conn, [step, step]))
    false
  } catch {
    MigrationError::DuplicateVersion(1L) => true
    _ => false
  }
  assert_true(duplicate)
}

///|
test "status merge refuses out-of-order inputs and incomplete ledger rows" {
  let first = Migration::new(version=1L, name="one", sql="SELECT 1")
  let second = Migration::new(version=2L, name="two", sql="SELECT 2")
  let fields = ["version", "name", "checksum"]
  let a = Row::new(fields, [Integer(1L), Text("a"), Null])
  let b = Row::new(fields, [Integer(2L), Text("b"), Null])
  for
    (steps, rows) in [
      ([second, first], []),
      ([first, second], [b, a]),
      ([first], [Row::new(fields, [Integer(1L), Text("a")])]),
    ] {
    let invalid = try {
      ignore(MigrationStatus::from_rows(steps, rows))
      false
    } catch {
      MigrationError::Db(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}
