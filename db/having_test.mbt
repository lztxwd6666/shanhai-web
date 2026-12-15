///|
test "HAVING expands named aggregates and binds WHERE before each comparison" {
  let base = Select::new("sales")
    .group_by(["team"], aggregates=[
      ("n", CountAll),
      ("earliest", Min("sales.owner")),
    ])
    .where_eq("tenant", Integer(7L))
  let query = base
    .having("n", AtLeast, Integer(2L))
    .where_filter(
      Filter::any([
        Filter::pred(Eq("region", Text("East"))),
        Filter::pred(IsNull("region")),
      ]),
    )
    .having("earliest", NotEqual, Text("O'Brien"))
    .order_by("n", Desc)
    .limit(1)
    .offset(2)
  let page = query.to_sql(style=Dollar)
  let body = "SELECT team, COUNT(*) AS n, MIN(sales.owner) AS earliest FROM sales WHERE tenant = $1 AND (region = $2 OR region IS NULL) GROUP BY team HAVING COUNT(*) >= $3 AND MIN(sales.owner) <> $4"
  assert_eq(page.text, body + " ORDER BY n DESC LIMIT 1 OFFSET 2")
  let count = query.to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM (" + body + ") AS grouped_rows",
  )
  assert_eq(page.params, [
    Integer(7L),
    Text("East"),
    Integer(2L),
    Text("O'Brien"),
  ])
  assert_eq(count.params, page.params)
  assert_eq(
    query.to_sql().text,
    "SELECT team, COUNT(*) AS n, MIN(sales.owner) AS earliest FROM sales WHERE tenant = ? AND (region = ? OR region IS NULL) GROUP BY team HAVING COUNT(*) >= ? AND MIN(sales.owner) <> ? ORDER BY n DESC LIMIT 1 OFFSET 2",
  )
  assert_eq(base.to_sql().params, [Integer(7L)])
}

///|
test "every HAVING comparison has a fixed operator and a bound value" {
  let base = Select::new("sales").group_by(["team"], aggregates=[
    ("mean", Avg("amount")),
  ])
  for
    (op, symbol) in [
      (@db.Equal, "="),
      (@db.NotEqual, "<>"),
      (@db.GreaterThan, ">"),
      (@db.AtLeast, ">="),
      (@db.LessThan, "<"),
      (@db.AtMost, "<="),
    ] {
    let sql = base.having("mean", op, Real(3.5)).to_sql()
    assert_true(
      sql.text.has_suffix(" GROUP BY team HAVING AVG(amount) " + symbol + " ?"),
    )
    assert_eq(sql.params, [Real(3.5)])
  }
}

///|
test "HAVING refuses ungrouped queries, unknown aliases and missing or incompatible values" {
  let base = Select::new("sales")
  let grouped = base.group_by(["team"], aggregates=[
    ("n", Count("amount")),
    ("gross", Sum("amount")),
    ("mean", Avg("amount")),
  ])
  for
    query in [
      base.having("n", Equal, Integer(1L)),
      base.distinct().having("n", Equal, Integer(1L)),
      grouped.having("team", Equal, Integer(1L)),
      grouped.having("missing", Equal, Integer(1L)),
      grouped.having("N", Equal, Integer(1L)),
      grouped.having("sales.n", Equal, Integer(1L)),
      grouped.having("n", Equal, Null),
      grouped.having("n", AtLeast, Real(2.5)),
      grouped.having("gross", LessThan, Text("9")),
      grouped.having("mean", AtMost, Real(0.0 / 0.0)),
      grouped.having("mean", AtMost, Real(1.0 / 0.0)),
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
}

///|
test "SQLite HAVING never resolves a colliding input column instead of the aggregate" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE sales (tenant INTEGER, team TEXT, n INTEGER DEFAULT 0, amount INTEGER); " +
    "INSERT INTO sales(tenant,team,amount) VALUES (7,'a',3),(7,'a',5),(7,'b',8),(7,'b',4),(7,'c',10),(7,'d',1),(7,'d',1),(7,'e',NULL),(7,'e',NULL),(8,'c',100)",
  )
  let query = Select::new("sales")
    .group_by(["team"], aggregates=[("n", CountAll), ("gross", Sum("amount"))])
    .having("n", AtLeast, Integer(2L))
    .where_eq("tenant", Integer(7L))
    .having("gross", AtLeast, Integer(7L))
    .order_by("team", Asc)
    .limit(1)
    .offset(1)
  let page = query.to_sql()
  let stmt = conn.prepare(page.text)
  defer stmt.finalize()
  let rows = stmt.all(page.params)
  assert_eq(rows.length(), 1)
  assert_eq(row_text(rows[0], "team"), Some("b"))
  assert_eq(row_int(rows[0], "gross"), Some(12L))
  let count = query.to_count_sql()
  let total = conn.prepare(count.text)
  defer total.finalize()
  assert_eq(row_int(total.all(count.params)[0], "n"), Some(2L))
}
