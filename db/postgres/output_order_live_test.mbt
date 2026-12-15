///|
async test "PostgreSQL output ordering pages distinct tuples by exact mixed-case and keyword labels" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE events (tenant int, category text, score int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO events VALUES (7,'a',1),(7,'a',1),(7,'a',3),(7,'b',1),(7,'b',2),(7,'c',0),(8,'z',9)",
    ),
  )
  let plain = @db.Select::new("events")
    .where_eq("tenant", @db.Integer(7L))
    .columns_as([("category", "Group"), ("score", "select")])
    .order_by_output("Group", @db.Desc)
    .order_by_output("select", @db.Asc)
    .limit(2)
    .offset(1)
  let page = plain.distinct()
  let rows = pg_join_rows(conn, page.to_sql(style=@db.Dollar))
  assert_eq(rows.map(row => row.names()), [
    ["Group", "select"],
    ["Group", "select"],
  ])
  assert_eq(
    rows.map(row => (@db.row_text(row, "Group"), @db.row_int(row, "select"))),
    [(Some("b"), Some(1L)), (Some("b"), Some(2L))],
  )
  let total = pg_join_rows(conn, page.to_count_sql(style=@db.Dollar))
  assert_eq(@db.row_int(total[0], "n"), Some(5L))
  let count = pg_join_rows(conn, plain.to_count_sql(style=@db.Dollar))
  assert_eq(@db.row_int(count[0], "n"), Some(6L))
}
