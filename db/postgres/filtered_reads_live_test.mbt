///|
async test "PgTable pages and counts the same rows its predicates update" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE members (id int PRIMARY KEY, name text, age int, archived text)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO members VALUES (8, 'Ada', 23, NULL), (1, 'Ada', 8, NULL), (2, '山海', 23, NULL), (4, 'Ada', 24, 'old'), (3, 'Ben', 23, NULL)",
    ),
  )
  let columns = ["id", "name", "archived"]
  let users = PgTable::new(
    name="members",
    id_column="id",
    columns~,
    decode=decode_pg_user,
  )
  columns.clear()
  assert_eq(users.columns, ["id", "name", "archived"])
  let filters = [
    @db.In("name", [@db.Text("Ada"), @db.Text("山海")]),
    @db.IsNull("archived"),
    @db.Ge("age", @db.Integer(18L)),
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
  assert_eq(users.count_where(conn, [@db.Eq("id", @db.Integer(99L))]), 0L)
  assert_eq(
    users.update_where(conn, [("archived", @db.Text("done"))], filters),
    2,
  )
  assert_eq(users.count_where(conn, filters), 0L)
  assert_eq(users.count(conn), 5L)
}
