///|
test "SQLite HAVING nullable totals preserves other rows in each group" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE sales (project INT, team TEXT, gross INT, amount INT);" +
    "INSERT INTO sales VALUES (7,'pending',10,NULL),(7,'pending',10,NULL)," +
    "(7,'unpriced',10,NULL),(7,'unpriced',10,NULL)," +
    "(7,'mixed',NULL,NULL),(7,'mixed',NULL,12)," +
    "(7,'zero',NULL,0),(7,'zero',NULL,NULL)," +
    "(7,'single',10,NULL),(8,'other',10,NULL),(8,'other',10,NULL)",
  )
  let base = Select::new("sales")
    .where_eq("project", Integer(7L))
    .group_by(["team"], aggregates=[
      ("Gross", Sum("amount")),
      ("RowsN", CountAll),
    ])
  let missing = base
    .having_null("Gross")
    .having("RowsN", AtLeast, Integer(2L))
    .order_by_output("team", Asc)
    .limit(1)
    .offset(1)
  let page = sqlite_join_rows(conn, missing.to_sql())
  assert_eq(page.map(row => row_text(row, "team")), [Some("unpriced")])
  assert_eq(page[0].get("Gross"), Some(Null))
  let count = sqlite_join_rows(conn, missing.to_count_sql())
  assert_eq(row_int(count[0], "n"), Some(2L))

  let available = base
    .having("RowsN", AtLeast, Integer(2L))
    .having_not_null("Gross")
    .order_by_output("team", Asc)
  let known = sqlite_join_rows(conn, available.to_sql())
  assert_eq(known.map(row => row_text(row, "team")), [
    Some("mixed"),
    Some("zero"),
  ])
  assert_eq(known.map(row => row_int(row, "Gross")), [Some(12L), Some(0L)])
  assert_eq(
    row_int(sqlite_join_rows(conn, available.to_count_sql())[0], "n"),
    Some(2L),
  )
}

///|
test "HAVING NULL checks do not consume placeholders or change count criteria" {
  let base = Select::new("sales")
    .where_eq("project", Integer(7L))
    .group_by(["team"], aggregates=[
      ("Gross", Sum("amount")),
      ("LastPaid", Max("paid_on")),
      ("RowsN", CountAll),
    ])
  let query = base
    .having("RowsN", AtLeast, Integer(2L))
    .having_null("Gross")
    .having_not_null("LastPaid")
    .having("RowsN", AtMost, Integer(8L))
    .order_by_output("team", Asc)
    .limit(5)
  for
    (style, p1, p2, p3) in [
      (@db.Question, "?", "?", "?"),
      (@db.Dollar, "$1", "$2", "$3"),
    ] {
    let expected = "SELECT team, SUM(amount) AS Gross, MAX(paid_on) AS LastPaid, COUNT(*) AS RowsN " +
      "FROM sales WHERE project = " +
      p1 +
      " GROUP BY team HAVING COUNT(*) >= " +
      p2 +
      " AND SUM(amount) IS NULL AND MAX(paid_on) IS NOT NULL AND COUNT(*) <= " +
      p3
    let sql = query.to_sql(style~)
    let count = query.to_count_sql(style~)
    assert_eq(sql.text, expected + " ORDER BY 1 ASC LIMIT 5")
    assert_eq(
      count.text,
      "SELECT COUNT(*) AS n FROM (" + expected + ") AS grouped_rows",
    )
    assert_eq(sql.params, [Integer(7L), Integer(2L), Integer(8L)])
    assert_eq(count.params, sql.params)
    assert_eq(base.to_sql(style~).params, [Integer(7L)])
  }
}

///|
test "SQLite HAVING can keep or omit the scalar NULL produced by no input rows" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sales (project INT, amount INT)")
  conn.exec("INSERT INTO sales VALUES (7,8)")
  let aggregate = Select::new("sales")
    .where_eq("project", Integer(9L))
    .aggregate([("Gross", Sum("amount"))])
  let missing = aggregate.having_null("Gross")
  let present = aggregate.having_not_null("Gross")
  let rows = sqlite_join_rows(conn, missing.to_sql())
  assert_eq(rows.map(row => row.get("Gross")), [Some(Null)])
  assert_eq(sqlite_join_rows(conn, present.to_sql()).length(), 0)
  assert_eq(
    row_int(sqlite_join_rows(conn, missing.to_count_sql())[0], "n"),
    Some(1L),
  )
  assert_eq(
    row_int(sqlite_join_rows(conn, present.to_count_sql())[0], "n"),
    Some(0L),
  )
}

///|
test "HAVING NULL checks require exact aggregate labels on pages and totals" {
  let base = Select::new("sales")
  let grouped = base.group_by(["team"], aggregates=[("Gross", Sum("amount"))])
  for
    query in [
      base.having_null("Gross"),
      base.distinct().having_not_null("Gross"),
      grouped.having_null("gross"),
      grouped.having_not_null("team"),
      grouped.having_not_null("Absent"),
      grouped.having("Gross", Equal, Null),
    ] {
    for count in [true, false] {
      let rejected = try {
        ignore(if count { query.to_count_sql() } else { query.to_sql() })
        false
      } catch {
        DbError::Invalid(_) => true
        e => raise e
      }
      assert_true(rejected)
    }
  }
}
