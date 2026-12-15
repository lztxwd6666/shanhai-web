///|
async test "PostgreSQL HAVING binds aggregate thresholds before paging and after WHERE" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE sales (tenant int, team text, n int DEFAULT 0, amount int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO sales(tenant,team,amount) VALUES (7,'a',3),(7,'a',5),(7,'b',8),(7,'b',4),(7,'c',10),(7,'d',1),(7,'d',1),(7,'e',NULL),(7,'e',NULL),(8,'c',100)",
    ),
  )
  let query = @db.Select::new("sales")
    .group_by(["team"], aggregates=[
      ("n", @db.CountAll),
      ("gross", @db.Sum("amount")),
    ])
    .having("n", @db.AtLeast, @db.Integer(2L))
    .where_eq("tenant", @db.Integer(7L))
    .having("gross", @db.AtLeast, @db.Integer(7L))
    .order_by("team", @db.Asc)
    .limit(1)
    .offset(1)
  let page = query.to_sql(style=@db.Dollar)
  let rows = conn.query_rows(page.text, params_of(page.params))
  assert_eq(rows.length(), 1)
  assert_eq(@db.row_text(rows[0], "team"), Some("b"))
  assert_eq(@db.row_int(rows[0], "gross"), Some(12L))
  let count = query.to_count_sql(style=@db.Dollar)
  let total = conn.query_rows(count.text, params_of(count.params))
  assert_eq(@db.row_int(total[0], "n"), Some(2L))
}
