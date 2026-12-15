///|
fn active_filter() -> Filter {
  Filter::any([
    Filter::pred(Eq("name", Text("O'Brien"))),
    Filter::all([
      Filter::pred(In("team", [Integer(2L), Integer(4L)])),
      Filter::negate(Filter::pred(IsNull("joined"))),
    ]),
  ])
}

///|
test "grouped filters preserve precedence and parameter order in every builder" {
  let query = Select::new("users")
    .where_eq("tenant", Integer(7L))
    .where_filter(active_filter())
    .where_pred(Ge("level", Integer(5L)))
    .limit(10)
  let page = query.to_sql(style=Dollar)
  let count = query.to_count_sql(style=Dollar)
  let clause = " WHERE tenant = $1 AND (name = $2 OR (team IN ($3, $4) AND NOT (joined IS NULL))) AND level >= $5"
  assert_eq(page.text, "SELECT * FROM users" + clause + " LIMIT 10")
  assert_eq(count.text, "SELECT COUNT(*) AS n FROM users" + clause)
  assert_eq(page.params, [
    Integer(7L),
    Text("O'Brien"),
    Integer(2L),
    Integer(4L),
    Integer(5L),
  ])
  assert_eq(count.params, page.params)
  let update = Update::new("users")
    .set("name", Text("Ada"))
    .where_filter(active_filter())
    .where_eq("id", Integer(1L))
    .to_sql(style=Dollar)
  assert_eq(
    update.text,
    "UPDATE users SET name = $1 WHERE (name = $2 OR (team IN ($3, $4) AND NOT (joined IS NULL))) AND id = $5",
  )
  assert_eq(update.params, [
    Text("Ada"),
    Text("O'Brien"),
    Integer(2L),
    Integer(4L),
    Integer(1L),
  ])
  let delete = Delete::new("users").where_filter(active_filter()).to_sql()
  assert_eq(
    delete.text,
    "DELETE FROM users WHERE (name = ? OR (team IN (?, ?) AND NOT (joined IS NULL)))",
  )
  assert_eq(delete.params, [Text("O'Brien"), Integer(2L), Integer(4L)])
}

///|
test "invalid or overly complex filters are rejected on reads and writes" {
  let mut deep = Filter::pred(IsNull("age"))
  for _ in 0..<33 {
    deep = Filter::negate(deep)
  }
  let mut wide = Filter::pred(IsNull("age"))
  for _ in 0..<12 {
    wide = Filter::any([wide, wide])
  }
  for
    group in [
      Filter::any([]),
      Filter::all([]),
      Filter::negate(Filter::all([])),
      Filter::any([active_filter(), Filter::pred(In("id", []))]),
      Filter::all([Filter::pred(IsNull("bad name"))]),
      deep,
      wide,
    ] {
    for op in 0..<5 {
      let rejected = try {
        match op {
          0 => ignore(Select::new("t").where_filter(group).to_sql())
          1 => ignore(Select::new("t").where_filter(group).to_count_sql())
          2 => ignore(exists_filter_sql("t", group))
          3 =>
            ignore(Update::new("t").set("x", Null).where_filter(group).to_sql())
          _ => ignore(Delete::new("t").where_filter(group).to_sql())
        }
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
test "a grouped filter snapshots its arrays and runs on SQLite" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER, tenant INTEGER, name TEXT); INSERT INTO users VALUES (1, 7, 'Ada'), (2, 7, 'Ben'), (3, 8, 'Ada'), (4, 7, NULL)",
  )
  let ids = [@db.Integer(2L)]
  let terms = [
    Filter::pred(Eq("name", Text("Ada"))),
    Filter::pred(In("id", ids)),
  ]
  let group = Filter::any(terms)
  ids.clear()
  terms.clear()
  let query = Select::new("users")
    .where_eq("tenant", Integer(7L))
    .where_filter(group)
    .order_by("id", Asc)
    .to_sql()
  let stmt = conn.prepare(query.text)
  defer stmt.finalize()
  assert_eq(stmt.all(query.params).map(row => row_int(row, "id")), [
    Some(1L),
    Some(2L),
  ])
  let delete = Delete::new("users").where_filter(Filter::negate(group)).to_sql()
  let remove = conn.prepare(delete.text)
  defer remove.finalize()
  remove.execute(delete.params)
  // NOT UNKNOWN stays UNKNOWN; the NULL name is not a match.
  assert_eq(conn.changes(), 0L)
}

///|
test "group bounds are inclusive and shared across all filters in a statement" {
  let leaf = Filter::pred(IsNull("age"))
  let mut deep = leaf
  for _ in 0..<32 {
    deep = deep.negate()
  }
  let query = Select::new("t")
    .where_filter(deep)
    .where_filter(Filter::any(Array::make(992, leaf)))
  let sql = query.to_count_sql()
  assert_eq(sql.params, [])
  let rejected = try {
    ignore(query.where_filter(Filter::all([leaf])).to_sql())
    false
  } catch {
    DbError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
}
