///|
async test "PostgreSQL grouped aggregates count result groups before pagination" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE sales (tenant int, team text, region text, amount int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO sales VALUES (7,'a','x',2), (7,'a','x',5), (7,'a','x',NULL), (7,'a','y',1), (7,'b','x',NULL), (7,NULL,'q',NULL), (8,'a','x',100)",
    ),
  )
  let query = @db.Select::new("sales")
    .columns(["team"])
    .where_eq("tenant", @db.Integer(7L))
    .group_by(["team", "region"], aggregates=[
      ("rows_n", @db.CountAll),
      ("paid_n", @db.Count("amount")),
      ("gross", @db.Sum("amount")),
      ("mean", @db.Avg("amount")),
      ("lowest", @db.Min("amount")),
      ("highest", @db.Max("amount")),
    ])
    .order_by("rows_n", @db.Desc)
    .order_by("team", @db.Asc)
    .limit(1)
  let page = query.to_sql(style=@db.Dollar)
  let rows = conn.query_rows(page.text, params_of(page.params))
  assert_eq(rows.length(), 1)
  let row = rows[0]
  assert_eq(row.length(), 7)
  assert_eq(@db.row_text(row, "team"), Some("a"))
  assert_eq(@db.row_int(row, "rows_n"), Some(3L))
  assert_eq(@db.row_int(row, "paid_n"), Some(2L))
  assert_eq(@db.row_int(row, "gross"), Some(7L))
  assert_eq(@db.row_double(row, "mean"), Some(3.5))
  assert_eq(@db.row_int(row, "lowest"), Some(2L))
  assert_eq(@db.row_int(row, "highest"), Some(5L))
  let count = query.to_count_sql(style=@db.Dollar)
  let total = conn.query_rows(count.text, params_of(count.params))
  assert_eq(@db.row_int(total[0], "n"), Some(4L))
}

///|
async test "PostgreSQL grouped result names keep exactly 63 ASCII bytes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let key = "k".repeat(63)
  let label = "n".repeat(63)
  assert_eq(key.length(), 63)
  assert_eq(label.length(), 63)
  ignore(conn.execute("CREATE TEMPORARY TABLE sales (" + key + " int)"))
  ignore(conn.execute("INSERT INTO sales VALUES (7), (7), (8)"))
  let query = @db.Select::new("pg_temp.sales")
    .group_by(["sales." + key], aggregates=[(label, @db.CountAll)])
    .order_by(label, @db.Desc)
    .limit(1)
  let page = query.to_sql(style=@db.Dollar)
  let row = conn.query_rows(page.text, params_of(page.params))[0]
  assert_eq(row.names(), [key, label])
  assert_eq(@db.row_int(row, key), Some(7L))
  assert_eq(@db.row_int(row, label), Some(2L))
  let count = query.to_count_sql(style=@db.Dollar)
  let total = conn.query_rows(count.text, params_of(count.params))
  assert_eq(@db.row_int(total[0], "n"), Some(2L))
}
