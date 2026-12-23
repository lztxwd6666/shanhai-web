///|
test "SQLite migrations persist in main alongside a temporary reporting ledger" {
  let conn = @db.Conn::open(path=":memory:")
  defer conn.close()
  conn.exec(
    "CREATE TEMP TABLE schema_migrations(version INTEGER PRIMARY KEY, name TEXT, checksum TEXT, applied_at INTEGER)",
  )
  conn.exec("INSERT INTO temp.schema_migrations VALUES(8, 'report', '', 0)")
  let steps = [
    @db.Migration::new(
      version=10L,
      name="products",
      sql="CREATE TABLE products (id INTEGER PRIMARY KEY)",
    ),
  ]
  assert_true(@db.run(conn, steps)[0].applied)
  assert_eq(@db.migration_status(conn, steps).map(item => item.state), [
    Verified,
  ])
  let main = conn.prepare("SELECT version FROM main.schema_migrations")
  defer main.finalize()
  let temporary = conn.prepare("SELECT version FROM temp.schema_migrations")
  defer temporary.finalize()
  assert_eq(main.all([]).map(row => @db.row_int(row, "version")), [Some(10L)])
  assert_eq(temporary.all([]).map(row => @db.row_int(row, "version")), [
    Some(8L),
  ])
  assert_false(@db.run(conn, steps)[0].applied)
}
