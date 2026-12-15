///|
test "DISTINCT keeps bound grouped filters and counts projected tuples before paging" {
  let base = Select::new("members")
    .columns(["members.team", "region"])
    .where_eq("tenant", Integer(7L))
    .where_filter(
      Filter::any([
        Filter::pred(Eq("team", Text("O'Brien"))),
        Filter::pred(IsNull("team")),
      ]),
    )
  let query = base
    .distinct()
    .distinct()
    .order_by("region", Asc)
    .limit(1)
    .offset(1)
  let page = query.to_sql(style=Dollar)
  assert_eq(
    page.text,
    "SELECT DISTINCT members.team, region FROM members WHERE tenant = $1 AND (team = $2 OR team IS NULL) ORDER BY region ASC LIMIT 1 OFFSET 1",
  )
  let count = query.to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM (SELECT DISTINCT members.team, region FROM members WHERE tenant = $1 AND (team = $2 OR team IS NULL)) AS distinct_rows",
  )
  assert_eq(count.params, [Integer(7L), Text("O'Brien")])
  assert_eq(page.params, count.params)
  assert_eq(
    query.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM (SELECT DISTINCT members.team, region FROM members WHERE tenant = ? AND (team = ? OR team IS NULL)) AS distinct_rows",
  )
  assert_eq(
    base.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM members WHERE tenant = ? AND (team = ? OR team IS NULL)",
  )
  assert_eq(
    Select::new("members").distinct().to_sql().text,
    "SELECT DISTINCT * FROM members",
  )
}

///|
test "DISTINCT counts validate the projected names they retain" {
  let query = Select::new("members").columns(["team name"]).distinct()
  let invalid = try {
    ignore(query.to_count_sql())
    false
  } catch {
    DbError::Invalid(_) => true
    _ => false
  }
  assert_true(invalid)
}

///|
test "SQLite DISTINCT totals include one NULL row and deduplicate complete tuples" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE members (tenant INTEGER, team TEXT, region TEXT); " +
    "INSERT INTO members VALUES (7,'a','x'), (7,'a','x'), (7,'a','y'), (7,NULL,'x'), (7,NULL,'x'), (8,'b','z')",
  )
  let base = Select::new("members")
    .where_eq("tenant", Integer(7L))
    .distinct()
    .order_by("team", Asc)
    .limit(1)
    .offset(1)
  for
    (columns, expected) in [(["team", "region"], 3L), (["team"], 2L), ([], 3L)] {
    let query = base.columns(columns)
    let page = query.to_sql()
    let rows = conn.prepare(page.text)
    defer rows.finalize()
    assert_eq(rows.all(page.params).length(), 1)
    let count = query.to_count_sql()
    let stmt = conn.prepare(count.text)
    defer stmt.finalize()
    assert_eq(row_int(stmt.all(count.params)[0], "n"), Some(expected))
  }
}
