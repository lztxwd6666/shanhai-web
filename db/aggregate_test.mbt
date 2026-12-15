///|
test "SQLite aggregate report returns one row even without matching input" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sales (account INTEGER, amount INTEGER)")
  let seed = conn.prepare("INSERT INTO sales VALUES (?, ?)")
  defer seed.finalize()
  for (account, amount) in [(1L, 3L), (1L, 5L), (2L, 10L)] {
    seed.execute([Integer(account), Integer(amount)])
  }
  for (account, n, gross) in [(1L, 2L, @db.Integer(8L)), (3L, 0L, @db.Null)] {
    let query = Select::new("sales")
      .where_eq("account", Integer(account))
      .aggregate([("n", CountAll), ("gross", Sum("amount"))])
    let sql = query.to_sql()
    let stmt = conn.prepare(sql.text)
    defer stmt.finalize()
    assert_eq(stmt.all(sql.params).map(r => r.values()), [[Integer(n), gross]])
    let count = query.limit(0).to_count_sql()
    let total = conn.prepare(count.text)
    defer total.finalize()
    assert_eq(total.all(count.params)[0].at(0), Some(Integer(1L)))
  }
}

///|
test "scalar aggregate reuses label and HAVING validation" {
  let query = Select::new("sales")
    .where_eq("account", Integer(3L))
    .aggregate([("n", CountAll)])
    .having("n", GreaterThan, Integer(0L))
    .order_by_output("n", Desc)
  let sql = query.to_sql(style=Dollar)
  assert_eq(
    sql.text,
    "SELECT COUNT(*) AS n FROM sales WHERE account = $1 HAVING COUNT(*) > $2 ORDER BY 1 DESC",
  )
  assert_eq(sql.params, [Integer(3L), Integer(0L)])
  for
    invalid in [
      Select::new("sales").aggregate([]),
      query.distinct(),
      query.columns(["account"]),
      Select::new("sales").group_by([], aggregates=[("n", CountAll)]),
    ] {
    let rejected = try {
      ignore(invalid.to_sql())
      false
    } catch {
      DbError::Invalid(_) => true
      e => raise e
    }
    assert_true(rejected)
  }
}
