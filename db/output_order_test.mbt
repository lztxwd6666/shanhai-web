///|
test "output ordering quotes exact declared labels without changing distinct count bindings" {
  let base = Select::new("events")
    .where_eq("tenant", @db.Integer(7L))
    .columns_as([("category", "Group"), ("score", "select")])
    .distinct()
  let page = base
    .order_by_output("Group", Desc)
    .order_by_output("select", Asc)
    .limit(3)
    .offset(1)
  for (style, param) in [(@db.Question, "?"), (@db.Dollar, "$1")] {
    let rows = "SELECT DISTINCT category AS \"Group\", score AS \"select\" FROM events WHERE tenant = " +
      param
    let sql = page.to_sql(style~)
    let count = page.to_count_sql(style~)
    assert_eq(
      sql.text,
      rows + " ORDER BY \"Group\" DESC, \"select\" ASC LIMIT 3 OFFSET 1",
    )
    assert_eq(
      count.text,
      "SELECT COUNT(*) AS n FROM (" + rows + ") AS distinct_rows",
    )
    assert_eq(sql.params, [@db.Integer(7L)])
    assert_eq(count.params, sql.params)
  }
  let conventional = base.order_by("category", Asc).order_by("score", Desc)
  assert_true(
    conventional.to_sql().text.has_suffix("ORDER BY category ASC, score DESC"),
  )
  assert_true(base.to_sql().text.has_suffix("WHERE tenant = ?"))
}

///|
fn assert_output_order_invalid(q : Select) -> Unit raise {
  for count in [false, true] {
    let invalid = try {
      ignore(
        if count {
          q.to_count_sql(style=Dollar)
        } else {
          q.to_sql(style=Dollar)
        },
      )
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "output ordering rejects undeclared labels, mixed order modes, and absent projections" {
  let base = Select::new("events")
  let aliased = base.columns_as([("category", "Group"), ("score", "Score")])
  let ordered = aliased.order_by_output("Group", Asc)
  for
    q in [
      base.order_by_output("Group", Asc),
      aliased.order_by_output("group", Asc),
      aliased.order_by_output("events.Group", Asc),
      aliased.order_by_output("", Asc),
      aliased.order_by_output("score desc", Asc),
      ordered.columns(["category"]),
      ordered.columns_as([("category", "Replacement")]),
      ordered.group_by(["category"], aggregates=[("n", CountAll)]),
      ordered.order_by("category", Desc),
      aliased.order_by("category", Desc).order_by_output("Group", Asc),
    ] {
    assert_output_order_invalid(q)
    assert_output_order_invalid(q.distinct())
  }
}

///|
test "SQLite output ordering pages distinct tuples by exact mixed-case and keyword labels" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE events (tenant int, category text, score int)",
  )
  conn.exec(
    "INSERT INTO events VALUES (7,'a',1),(7,'a',1),(7,'a',3),(7,'b',1),(7,'b',2),(7,'c',0),(8,'z',9)",
  )
  let plain = Select::new("events")
    .where_eq("tenant", @db.Integer(7L))
    .columns_as([("category", "Group"), ("score", "select")])
    .order_by_output("Group", Desc)
    .order_by_output("select", Asc)
    .limit(2)
    .offset(1)
  let page = plain.distinct()
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows.map(row => row.names()), [
    ["Group", "select"],
    ["Group", "select"],
  ])
  assert_eq(rows.map(row => (row_text(row, "Group"), row_int(row, "select"))), [
    (Some("b"), Some(1L)),
    (Some("b"), Some(2L)),
  ])
  let total = sqlite_join_rows(conn, page.to_count_sql())
  assert_eq(row_int(total[0], "n"), Some(5L))
  let count = sqlite_join_rows(conn, plain.to_count_sql())
  assert_eq(row_int(count[0], "n"), Some(6L))
}

///|
test "grouped output sort uses exact projected labels and follows projection order" {
  let grouped = Select::new("sales")
    .where_eq("tenant", @db.Integer(7L))
    .group_by(["sales.Team", "sales.Region"], aggregates=[
      ("RowsN", @db.CountAll),
      ("Gross", @db.Sum("amount")),
    ])
    .having("RowsN", AtLeast, @db.Integer(2L))
  let projected = grouped.columns(["sales.Region", "sales.Team"])
  let ordered = projected
    .order_by_output("RowsN", Desc)
    .order_by_output("Team", Asc)
    .order_by_output("Region", Desc)
    .limit(3)
    .offset(1)
  for style in [@db.Question, @db.Dollar] {
    let select = projected.to_sql(style~)
    let page = ordered.to_sql(style~)
    assert_eq(
      page.text,
      select.text + " ORDER BY 3 DESC, 2 ASC, 1 DESC LIMIT 3 OFFSET 1",
    )
    assert_eq(page.params, [@db.Integer(7L), @db.Integer(2L)])
    let count = ordered.to_count_sql(style~)
    assert_eq(count.text, projected.to_count_sql(style~).text)
    assert_eq(count.params, page.params)
    assert_true(
      grouped.order_by_output("Region", Asc).to_sql(style~).text.has_suffix(
        "ORDER BY 2 ASC",
      ),
    )
  }

  let subset = grouped.columns(["sales.Team"])
  assert_true(
    subset.order_by_output("Gross", Desc).to_sql().text.has_suffix(
      "ORDER BY 3 DESC",
    ),
  )
  for
    query in [
      subset.order_by_output("Region", Asc),
      subset.order_by_output("sales.Team", Asc),
      subset.order_by_output("team", Asc),
      subset.order_by_output("ROWSN", Desc),
      subset.order_by_output("", Asc),
      subset.order_by_output("3", Asc),
      subset.order_by_output("Team", Asc).order_by("RowsN", Desc),
      subset.order_by("RowsN", Desc).order_by_output("Team", Asc),
      subset.order_by_output("Team", Asc).columns(["sales.Region"]),
      subset.order_by_output("RowsN", Desc).distinct(),
      subset.columns([""]).order_by_output("RowsN", Desc),
      subset.columns(["sales."]).order_by_output("RowsN", Desc),
    ] {
    assert_output_order_invalid(query)
  }
}

///|
test "SQLite grouped output sort pages mixed-case labels without renaming columns" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TEMPORARY TABLE sales (tenant int, Team text, region text)")
  conn.exec(
    "INSERT INTO sales VALUES (7,'alpha','x'), (7,'alpha','x'), (7,'alpha','x'), (7,'bravo','x'), (7,'bravo','x'), (7,'bravo','x'), (7,'charlie','y'), (7,'charlie','y'), (7,'drop','z'), (8,'ignore','z'), (8,'ignore','z')",
  )
  let base = Select::new("sales")
    .columns(["sales.TEAM"])
    .where_eq("tenant", @db.Integer(7L))
    .group_by(["sales.TEAM", "sales.region"], aggregates=[
      ("RowsN", @db.CountAll),
    ])
    .having("RowsN", AtLeast, @db.Integer(2L))
  let page = base
    .order_by_output("RowsN", Desc)
    .order_by_output("TEAM", Asc)
    .limit(1)
    .offset(1)
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows.length(), 1)
  let row = rows[0]
  assert_eq(row.names(), ["Team", "RowsN"])
  assert_eq(row_text(row, "Team"), Some("bravo"))
  assert_eq(row_int(row, "RowsN"), Some(3L))
  let total = sqlite_join_rows(conn, page.to_count_sql())
  assert_eq(row_int(total[0], "n"), Some(3L))
}
