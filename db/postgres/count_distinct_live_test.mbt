///|
async test "PostgreSQL grouped distinct buyer counts take bound HAVING thresholds" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMP TABLE sales (account bigint, customer text)"),
  )
  let insert = "INSERT INTO sales VALUES ($1, $2)"
  let customers : Array[Param] = [Text("Ada"), Text("Ada"), Text("Ben"), Null]
  for customer in customers {
    ignore(conn.execute_params(insert, [Int(7L), customer]))
  }
  ignore(conn.execute_params(insert, [Int(8L), Text("Ada")]))
  let report = @db.Select::new("sales")
    .group_by(["account"], aggregates=[("sales_n", @db.CountAll)])
    .count_distinct("customer", label="buyers")
    .having("buyers", @db.AtLeast, @db.Integer(2L))
    .order_by_output("buyers", @db.Desc)
  let sql = report.to_sql(style=@db.Dollar)
  assert_eq(conn.query_params(sql.text, params_of(sql.params)), [
    [Some("7"), Some("4"), Some("2")],
  ])
  let total = report.limit(0).to_count_sql(style=@db.Dollar)
  assert_eq(conn.query_params(total.text, params_of(total.params)), [
    [Some("1")],
  ])
}
