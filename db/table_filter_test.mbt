///|
test "SQLite tables share one grouped filter across pages, counts and guarded writes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE members (id INTEGER PRIMARY KEY, name TEXT, tenant INTEGER); " +
    "INSERT INTO members VALUES (8, 'Ada', 7), (4, 'Ada', 8), (2, 'Ben', 7), (1, 'Else', 7)",
  )
  let members = Table::new(
    name="members",
    id_column="id",
    columns=["id", "name"],
    decode=row => row_int(row, "id"),
  )
  let filter = Filter::all([
    Filter::pred(Eq("tenant", Integer(7L))),
    Filter::any([
      Filter::pred(Eq("id", Integer(2L))),
      Filter::pred(Ne("id", Integer(8L))).negate(),
    ]),
  ])
  assert_eq(members.count_filter(conn, filter), 2L)
  assert_eq(members.list_filter(conn, filter, limit=1, offset=1), [8L])
  assert_eq(members.list_filter(conn, filter, limit=0), [])
  assert_eq(
    members.update_filter(conn, [("name", Text("O'Brien"))], filter),
    2L,
  )
  assert_eq(members.count_where(conn, [Eq("name", Text("O'Brien"))]), 2L)
  for op in 0..<5 {
    let rejected = try {
      match op {
        0 => ignore(members.list_filter(conn, filter, offset=1))
        1 => ignore(members.count_filter(conn, Filter::all([])))
        2 =>
          ignore(members.update_filter(conn, [("tenant", Integer(8L))], filter))
        3 =>
          ignore(members.update_filter(conn, [("name", Null)], Filter::any([])))
        _ => ignore(members.delete_filter(conn, Filter::any([]).negate()))
      }
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(members.delete_filter(conn, filter), 2L)
  assert_eq(members.delete_filter(conn, filter), 0L)
  assert_eq(members.list(conn), [1L, 4L])
}
