///|
async test "PostgreSQL DISTINCT counts retain NULL and whole tuples before pagination" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE members (tenant int, team text, region text)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO members VALUES (7,'a','x'), (7,'a','x'), (7,'a','y'), (7,NULL,'x'), (7,NULL,'x'), (8,'b','z')",
    ),
  )
  let base = @db.Select::new("members")
    .distinct()
    .where_eq("tenant", @db.Integer(7L))
    .order_by("team", @db.Asc)
    .limit(1)
    .offset(1)
  for
    (columns, expected) in [(["team", "region"], 3L), (["team"], 2L), ([], 3L)] {
    let query = base.columns(columns)
    let page = query.to_sql(style=@db.Dollar)
    assert_eq(conn.query_rows(page.text, params_of(page.params)).length(), 1)
    let count = query.to_count_sql(style=@db.Dollar)
    let rows = conn.query_rows(count.text, params_of(count.params))
    assert_eq(@db.row_int(rows[0], "n"), Some(expected))
  }
}
