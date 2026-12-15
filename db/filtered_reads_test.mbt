///|
test "a filtered count keeps bindings but ignores projection, order and pagination" {
  let base = Select::new("members")
    .columns(["id", "name"])
    .where_eq("region", Text("华东"))
  let query = base
    .where_all([In("level", [Integer(2L), Integer(4L)]), IsNull("archived")])
    .where_pred(Ge("score", Integer(10L)))
    .order_by("id", Asc)
    .limit(5)
    .offset(10)
  let page = query.to_sql(style=Dollar)
  assert_eq(
    page.text,
    "SELECT id, name FROM members WHERE region = $1 AND level IN ($2, $3) AND archived IS NULL AND score >= $4 ORDER BY id ASC LIMIT 5 OFFSET 10",
  )
  let count = query.to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM members WHERE region = $1 AND level IN ($2, $3) AND archived IS NULL AND score >= $4",
  )
  assert_eq(count.params, [
    Text("华东"),
    Integer(2L),
    Integer(4L),
    Integer(10L),
  ])
  assert_eq(page.params, count.params)
  let sqlite = query.to_count_sql()
  assert_eq(
    sqlite.text,
    "SELECT COUNT(*) AS n FROM members WHERE region = ? AND level IN (?, ?) AND archived IS NULL AND score >= ?",
  )
  assert_eq(sqlite.params, count.params)
  assert_eq(
    base.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM members WHERE region = ?",
  )
}

///|
test "negative page sizes never disable the SQLite limit" {
  for style in [@db.Question, @db.Dollar] {
    for
      query in [
        Select::new("members").limit(-1),
        Select::new("members").limit(1).offset(-1),
      ] {
      let rejected = try {
        ignore(query.to_sql(style~))
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected)
    }
    assert_eq(
      Select::new("members").limit(0).to_sql(style~).text,
      "SELECT * FROM members LIMIT 0",
    )
  }
}

///|
test "SQLite typed reads filter before pagination and count matching null rows" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER, archived TEXT); " +
    "INSERT INTO users VALUES (8, 'Ada', 23, NULL), (1, 'Ada', 8, NULL), (2, '山海', 23, NULL), (4, 'Ada', 24, 'old'), (3, 'Ben', 23, NULL)",
  )
  let columns = ["id", "name", "age", "archived"]
  let users = Table::new(
    name="users",
    id_column="id",
    columns~,
    decode=decode_user,
  )
  columns.clear()
  assert_eq(users.columns, ["id", "name", "age", "archived"])
  let filters : Array[Predicate] = [
    In("name", [Text("Ada"), Text("山海")]),
    IsNull("archived"),
    Ge("age", Integer(18L)),
  ]
  assert_eq(users.count_where(conn, filters), 2L)
  assert_eq(users.count_where(conn, []), users.count(conn))
  assert_eq(users.list_where(conn, filters).map(u => u.id), [2L, 8L])
  let page = users.list_where(conn, filters, limit=1, offset=1)
  assert_eq(page.length(), 1)
  assert_eq(page[0].name, "Ada")
  assert_eq(page[0].id, 8L)
  assert_eq(users.list_where(conn, filters, limit=0).length(), 0)
  assert_eq(users.list_where(conn, filters, limit=1, offset=2).length(), 0)
  assert_eq(users.count_where(conn, [Eq("id", Integer(99L))]), 0L)
  // The same predicate selects exactly the two rows the write will touch.
  assert_eq(users.update_where(conn, [("archived", Text("done"))], filters), 2L)
  assert_eq(users.count_where(conn, filters), 0L)
  assert_eq(users.count(conn), 5L)
}
