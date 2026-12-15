///|
test "columns_as snapshots the whole projection and shares it with a distinct count" {
  let labels = [("staff.id", "staff_id"), ("boss.id", "boss_id")]
  let joined = Select::new("staff")
    .left_join_as("staff", "boss", "staff.boss_id", "boss.id")
    .where_eq("staff.team", Integer(7L))
  let query = joined
    .columns(["staff.team"])
    .columns_as(labels)
    .order_by("boss.id", Asc)
    .limit(2)
    .offset(1)
  labels[0] = ("staff.team", "ignored")
  labels.clear()
  let filtered = "staff LEFT JOIN staff AS boss ON staff.boss_id = boss.id WHERE staff.team = $1"
  let projection = "staff.id AS \"staff_id\", boss.id AS \"boss_id\" FROM " +
    filtered
  let page = query.to_sql(style=Dollar)
  let total = query.to_count_sql(style=Dollar)
  assert_eq(
    page.text,
    "SELECT " + projection + " ORDER BY boss.id ASC LIMIT 2 OFFSET 1",
  )
  assert_eq(total.text, "SELECT COUNT(*) AS n FROM " + filtered)
  assert_eq(total.params, [Integer(7L)])
  assert_eq(page.params, total.params)
  let unique = query.distinct().to_count_sql(style=Dollar)
  assert_eq(
    unique.text,
    "SELECT COUNT(*) AS n FROM (SELECT DISTINCT " +
    projection +
    ") AS distinct_rows",
  )
  assert_eq(unique.params, total.params)
  assert_true(
    query.columns(["boss.id"]).to_sql().text.has_prefix("SELECT boss.id FROM "),
  )
  assert_true(query.columns([]).to_sql().text.has_prefix("SELECT * FROM "))
}

///|
fn reject_projection(query : Select, style : Placeholder) -> Unit raise {
  for count in [false, true] {
    let rejected = try {
      ignore(
        if count {
          query.to_count_sql(style~)
        } else {
          query.to_sql(style~)
        },
      )
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "columns_as validates bare unique labels and source names and disallows grouping" {
  let base = Select::new("sales")
  let labeled = base.columns_as([("sales.team", "team_id")])
  for
    fields in [
      [],
      [("sales.*", "items")],
      [("name as other", "label")],
      [(".name", "label")],
      [("name", "")],
      [("name", "t.label")],
      [("name", "two words")],
      [("team", "Label"), ("region", "LABEL")],
    ] {
    reject_projection(base.columns_as(fields), Question)
    reject_projection(base.columns_as(fields).distinct(), Dollar)
  }
  let grouped = base.group_by(["team"], aggregates=[("n", CountAll)])
  reject_projection(grouped.columns_as([("team", "name")]), Question)
  reject_projection(
    labeled.group_by(["team"], aggregates=[("n", CountAll)]),
    Dollar,
  )
  assert_eq(
    labeled
    .group_by(["team"], aggregates=[("n", CountAll)])
    .columns(["team"])
    .to_sql().text,
    "SELECT team, COUNT(*) AS n FROM sales GROUP BY team",
  )
}

///|
test "columns_as caps PostgreSQL output labels without restricting SQLite" {
  let at_limit = "l".repeat(63)
  let over = at_limit + "x"
  let q = Select::new("sales").columns_as([("sales.team", over)])
  reject_projection(q, Dollar)
  reject_projection(q.distinct(), Dollar)
  assert_eq(q.to_sql().text, "SELECT sales.team AS \"" + over + "\" FROM sales")
  assert_true(q.distinct().to_count_sql().text.contains("AS \"" + over + "\""))
  let valid = Select::new("sales").columns_as([("sales.team", at_limit)])
  assert_true(
    valid.to_sql(style=Dollar).text.contains("AS \"" + at_limit + "\""),
  )
}

///|
test "SQLite names same-named self-join results without changing distinct tuple counts" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE staff (id INTEGER PRIMARY KEY, boss_id int, team int); " +
    "INSERT INTO staff VALUES (1,NULL,7),(2,1,7),(3,1,7),(4,2,7),(5,NULL,8)",
  )
  let base = Select::new("staff")
    .left_join_as("staff", "boss", "staff.boss_id", "boss.id")
    .where_eq("staff.team", Integer(7L))
  let query = base
    .columns_as([("staff.team", "staff_team"), ("boss.id", "boss_id")])
    .distinct()
    .order_by("staff.team", Asc)
    .order_by("boss.id", Asc)
    .limit(1)
  let rows = sqlite_join_rows(conn, query.to_sql())
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].names(), ["staff_team", "boss_id"])
  assert_eq(rows[0].get("staff_team"), Some(Integer(7L)))
  let total = sqlite_join_rows(conn, query.to_count_sql())
  assert_eq(row_int(total[0], "n"), Some(3L))
  let roles = sqlite_join_rows(
    conn,
    base
    .columns_as([("staff.id", "Staff_ID"), ("boss.id", "select")])
    .order_by("staff.id", Asc)
    .to_sql(),
  )
  assert_eq(roles[0].names(), ["Staff_ID", "select"])
  assert_eq(roles[0].get("Staff_ID"), Some(Integer(1L)))
  assert_eq(roles[0].get("select"), Some(Null))
}
