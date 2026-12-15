///|
test "grouped aggregates snapshot identifiers and share bindings with the unpaged group count" {
  let keys = ["sales.team", "region"]
  let measures = [("n", @db.CountAll), ("gross", @db.Sum("sales.amount"))]
  let base = Select::new("sales")
    .where_eq("tenant", Integer(7L))
    .where_filter(
      Filter::any([
        Filter::pred(Eq("owner", Text("O'Brien"))),
        Filter::pred(IsNull("owner")),
      ]),
    )
  let query = base
    .group_by(keys, aggregates=measures)
    .order_by("n", Desc)
    .limit(3)
    .offset(2)
  keys.clear()
  measures.clear()
  let page = query.to_sql(style=Dollar)
  let rows = "SELECT sales.team, region, COUNT(*) AS n, SUM(sales.amount) AS gross FROM sales WHERE tenant = $1 AND (owner = $2 OR owner IS NULL) GROUP BY sales.team, region"
  assert_eq(page.text, rows + " ORDER BY n DESC LIMIT 3 OFFSET 2")
  let count = query.to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM (" + rows + ") AS grouped_rows",
  )
  assert_eq(page.params, [Integer(7L), Text("O'Brien")])
  assert_eq(count.params, page.params)
  assert_eq(
    query.to_sql().text,
    "SELECT sales.team, region, COUNT(*) AS n, SUM(sales.amount) AS gross FROM sales WHERE tenant = ? AND (owner = ? OR owner IS NULL) GROUP BY sales.team, region ORDER BY n DESC LIMIT 3 OFFSET 2",
  )
  assert_eq(
    base.to_sql().text,
    "SELECT * FROM sales WHERE tenant = ? AND (owner = ? OR owner IS NULL)",
  )
}

///|
test "grouped projections reject ambiguous, ungrouped and expression-shaped names" {
  let base = Select::new("sales")
  let measures = [("n", @db.CountAll)]
  let grouped = base.group_by(["team"], aggregates=measures)
  for
    query in [
      base.group_by([], aggregates=measures),
      base.group_by(["team"], aggregates=[]),
      base.group_by(["team", "TEAM"], aggregates=measures),
      base.group_by(["sales.team", "team"], aggregates=measures),
      base.group_by(["team code"], aggregates=measures),
      base.group_by(["team"], aggregates=[("team.n", CountAll)]),
      base.group_by(["sales.team"], aggregates=[("TEAM", CountAll)]),
      base.group_by(["team"], aggregates=[("n", CountAll), ("N", Sum("amount"))]),
      base.group_by(["team"], aggregates=[("gross", Sum("amount + tax"))]),
      grouped.distinct(),
      grouped.columns(["team", "team"]),
      grouped.columns(["owner"]),
      base.columns(["owner"]).group_by(["team"], aggregates=measures),
    ] {
    for count in [true, false] {
      let rejected = try {
        ignore(if count { query.to_count_sql() } else { query.to_sql() })
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected)
    }
  }
  let rejected = try {
    ignore(grouped.order_by("owner", Asc).to_sql())
    false
  } catch {
    DbError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "SQLite grouped aggregates count groups, not records or projected keys" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE sales (tenant INTEGER, team TEXT, region TEXT, amount INTEGER); " +
    "INSERT INTO sales VALUES (7,'a','x',2), (7,'a','x',5), (7,'a','x',NULL), (7,'a','y',1), (7,'b','x',NULL), (7,NULL,'q',NULL), (8,'a','x',100)",
  )
  let query = Select::new("sales")
    .columns(["team"])
    .where_eq("tenant", Integer(7L))
    .group_by(["team", "region"], aggregates=[
      ("rows_n", CountAll),
      ("paid_n", Count("amount")),
      ("gross", Sum("amount")),
      ("mean", Avg("amount")),
      ("lowest", Min("amount")),
      ("highest", Max("amount")),
    ])
    .order_by("rows_n", Desc)
    .order_by("team", Asc)
    .limit(1)
  let page = query.to_sql()
  let stmt = conn.prepare(page.text)
  defer stmt.finalize()
  let rows = stmt.all(page.params)
  assert_eq(rows.length(), 1)
  let row = rows[0]
  assert_eq(row.length(), 7)
  assert_eq(row_text(row, "team"), Some("a"))
  assert_eq(row_int(row, "rows_n"), Some(3L))
  assert_eq(row_int(row, "paid_n"), Some(2L))
  assert_eq(row_int(row, "gross"), Some(7L))
  assert_eq(row_double(row, "mean"), Some(3.5))
  assert_eq(row_int(row, "lowest"), Some(2L))
  assert_eq(row_int(row, "highest"), Some(5L))
  let count = query.to_count_sql()
  let total = conn.prepare(count.text)
  defer total.finalize()
  assert_eq(row_int(total.all(count.params)[0], "n"), Some(4L))
}

///|
test "PostgreSQL grouped projections and counts reject truncated result names" {
  let edge = "a".repeat(63)
  assert_eq(edge.length(), 63)
  let a = edge + "a"
  let b = edge + "b"
  let base = Select::new("sales")
  for
    query in [
      base.group_by(["team"], aggregates=[(a, CountAll), (b, Sum("amount"))]),
      base.group_by(["sales." + a], aggregates=[(edge, CountAll)]),
      base.group_by(["team"], aggregates=[(a, CountAll)]),
      base.group_by(["sales." + a], aggregates=[("n", CountAll)]),
    ] {
    for count in [false, true] {
      let rejected = try {
        ignore(
          if count {
            query.to_count_sql(style=Dollar)
          } else {
            query.to_sql(style=Dollar)
          },
        )
        false
      } catch {
        DbError::Invalid(message) => message.contains("63 bytes")
        _ => false
      }
      assert_true(rejected)
    }
  }
  let qualified = "public." + edge + ".team"
  let boundary = base.group_by([qualified], aggregates=[(edge, CountAll)])
  assert_true(boundary.to_sql(style=Dollar).text.contains("AS " + edge))
  assert_true(boundary.to_count_sql(style=Dollar).text.contains(qualified))
}

///|
test "SQLite grouped rows keep long distinct labels including qualified key tails" {
  let conn = Conn::memory()
  defer conn.close()
  let edge = "a".repeat(63)
  let key = edge + "a"
  let label = edge + "b"
  conn.exec("CREATE TABLE sales (" + key + " INTEGER)")
  conn.exec("INSERT INTO sales VALUES (7), (7), (8)")
  let query = Select::new("sales")
    .group_by(["sales." + key], aggregates=[(label, CountAll)])
    .order_by(label, Desc)
    .limit(1)
  let page = query.to_sql()
  let stmt = conn.prepare(page.text)
  defer stmt.finalize()
  let rows = stmt.all(page.params)
  assert_eq(rows[0].names(), [key, label])
  assert_eq(row_int(rows[0], key), Some(7L))
  assert_eq(row_int(rows[0], label), Some(2L))
  let count = query.to_count_sql()
  let total = conn.prepare(count.text)
  defer total.finalize()
  assert_eq(row_int(total.all(count.params)[0], "n"), Some(2L))
}
