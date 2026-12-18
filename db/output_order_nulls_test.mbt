///|
test "SQLite pages nullable grouped totals last without ordering the group count" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sales (tenant INTEGER, team TEXT, amount INTEGER)")
  conn.exec(
    "INSERT INTO sales VALUES (7,'pending',NULL),(7,'paid',3),(7,'paid',2),(7,'small',1),(8,'other',0)",
  )
  let report = Select::new("sales")
    .where_eq("tenant", Integer(7L))
    .group_by(["sales.team"], aggregates=[
      ("Gross", Sum("amount")),
      ("RowsN", CountAll),
    ])
    .having("RowsN", AtLeast, Integer(1L))
  let legacy = report
    .order_by_output("Gross", Asc)
    .order_by_output("team", Asc)
    .limit(2)
  let page = report
    .order_by_output_nulls("Gross", Asc, nulls_first=false)
    .order_by_output("team", Asc)
    .limit(2)
  assert_eq(
    sqlite_join_rows(conn, legacy.to_sql()).map(row => row_text(row, "team")),
    [Some("pending"), Some("small")],
  )
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows.map(row => row_text(row, "team")), [
    Some("small"),
    Some("paid"),
  ])
  assert_eq(rows.map(row => row_int(row, "Gross")), [Some(1L), Some(5L)])
  assert_eq(
    row_int(sqlite_join_rows(conn, page.to_count_sql())[0], "n"),
    Some(3L),
  )
  for style in [@db.Question, @db.Dollar] {
    let sql = page.to_sql(style~)
    assert_eq(
      sql.text,
      report.to_sql(style~).text + " ORDER BY 2 ASC NULLS LAST, 1 ASC LIMIT 2",
    )
    assert_eq(sql.params, [Integer(7L), Integer(1L)])
    let count = page.to_count_sql(style~)
    assert_eq(count.text, report.to_count_sql(style~).text)
    assert_eq(count.params, sql.params)
  }
}

///|
test "explicit NULL placement follows exact output labels and per-key call order" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE tasks (tenant INT, deadline INT, name TEXT, rank_value INT)",
  )
  conn.exec(
    "INSERT INTO tasks VALUES (7,NULL,'alpha',NULL),(7,NULL,'alpha',9),(7,NULL,'beta',2)," +
    "(7,5,'gamma',1),(7,5,'gamma',1),(8,NULL,'other',0)",
  )
  let base = Select::new("tasks")
    .columns_as([
      ("deadline", "Order"),
      ("name", "Item"),
      ("rank_value", "Rank"),
    ])
    .where_eq("tenant", Integer(7L))
    .distinct()
  let page = base
    .order_by_output_nulls("Order", Desc, nulls_first=true)
    .order_by_output("Item", Asc)
    .order_by_output_nulls("Rank", Asc, nulls_first=false)
    .limit(2)
    .offset(1)
  for (style, placeholder) in [(@db.Question, "?"), (@db.Dollar, "$1")] {
    let plain = "SELECT DISTINCT deadline AS \"Order\", name AS \"Item\", rank_value AS \"Rank\" FROM tasks WHERE tenant = " +
      placeholder
    let sql = page.to_sql(style~)
    assert_eq(
      sql.text,
      plain +
      " ORDER BY \"Order\" DESC NULLS FIRST, \"Item\" ASC, \"Rank\" ASC NULLS LAST LIMIT 2 OFFSET 1",
    )
    assert_eq(sql.params, [Integer(7L)])
    let count = page.to_count_sql(style~)
    assert_eq(
      count.text,
      "SELECT COUNT(*) AS n FROM (" + plain + ") AS distinct_rows",
    )
    assert_eq(count.params, sql.params)
  }
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows[0].names(), ["Order", "Item", "Rank"])
  assert_eq(rows.map(row => row.values()), [
    [Null, Text("alpha"), Null],
    [Null, Text("beta"), Integer(2L)],
  ])
  assert_eq(
    row_int(sqlite_join_rows(conn, page.to_count_sql())[0], "n"),
    Some(4L),
  )
}

///|
test "nullable output sorts retain exact-label and mixed-mode validation on pages and counts" {
  let base = Select::new("tasks")
  let aliased = base.columns_as([("deadline", "Order")])
  let ordered = aliased.order_by_output_nulls("Order", Asc, nulls_first=false)
  for
    query in [
      base.order_by_output_nulls("Order", Asc, nulls_first=false),
      aliased.order_by_output_nulls("order", Asc, nulls_first=false),
      ordered.order_by("deadline", Asc),
      aliased
      .order_by_nulls("deadline", Asc, nulls_first=true)
      .order_by_output_nulls("Order", Desc, nulls_first=false),
      ordered.columns_as([("deadline", "Due")]),
    ] {
    assert_output_order_invalid(query)
  }
}
