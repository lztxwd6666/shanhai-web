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
test "scalar aggregate HAVING requires Dollar style and renders PG SQL" {
  let aggregate = Select::new("sales")
    .where_eq("project", Integer(9L))
    .aggregate([("Gross", Sum("amount"))])
  for
    query in [
      aggregate.having_null("Gross"),
      aggregate.having_not_null("Gross"),
      aggregate.having("Gross", Equal, Integer(1L)),
    ] {
    for count in [true, false] {
      let rejected = try {
        ignore(
          if count {
            query.to_count_sql(style=Question)
          } else {
            query.to_sql(style=Question)
          },
        )
        false
      } catch {
        DbError::Invalid(_) => true
        e => raise e
      }
      assert_true(rejected)
    }
  }
  let missing = aggregate.having_null("Gross").to_sql(style=Dollar)
  assert_eq(
    missing.text,
    "SELECT SUM(amount) AS Gross FROM sales WHERE project = $1 HAVING SUM(amount) IS NULL",
  )
  assert_eq(missing.params, [Integer(9L)])
  let present = aggregate.having_not_null("Gross").to_sql(style=Dollar)
  assert_eq(
    present.text,
    "SELECT SUM(amount) AS Gross FROM sales WHERE project = $1 HAVING SUM(amount) IS NOT NULL",
  )
  let count = aggregate.having_null("Gross").to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM (SELECT SUM(amount) AS Gross FROM sales WHERE project = $1 HAVING SUM(amount) IS NULL) AS grouped_rows",
  )
  assert_eq(count.params, [Integer(9L)])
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
