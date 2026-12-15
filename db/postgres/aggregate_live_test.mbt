///|
async test "PostgreSQL aggregate reports zero and NULL for an empty bound filter" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMP TABLE sales (account bigint, amount bigint)"),
  )
  ignore(
    conn.execute_params("INSERT INTO sales VALUES ($1, $2), ($1, $3)", [
      Int(1L),
      Int(3L),
      Int(5L),
    ]),
  )
  for (account, n, gross) in [(1L, "2", Some("8")), (2L, "0", None)] {
    let report = @db.Select::new("sales")
      .where_eq("account", @db.Integer(account))
      .aggregate([("n", @db.CountAll), ("gross", @db.Sum("amount"))])
    let sql = report.to_sql(style=@db.Dollar)
    assert_eq(conn.query_params(sql.text, params_of(sql.params)), [
      [Some(n), gross],
    ])
    let count = report
      .having("n", @db.GreaterThan, @db.Integer(0L))
      .limit(0)
      .to_count_sql(style=@db.Dollar)
    let expected = if account == 1L { "1" } else { "0" }
    assert_eq(conn.query_params(count.text, params_of(count.params)), [
      [Some(expected)],
    ])
  }
}
