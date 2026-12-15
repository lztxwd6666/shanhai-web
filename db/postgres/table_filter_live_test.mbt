///|
async test "PgTable applies one grouped filter to paging and guarded writes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE members (id int PRIMARY KEY, name text, tenant int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO members VALUES (8, 'Ada', 7), (4, 'Ada', 8), (2, 'Ben', 7), (1, 'Else', 7)",
    ),
  )
  let members = PgTable::new(
    name="members",
    id_column="id",
    columns=["id", "name"],
    decode=decode_pg_user,
  )
  let filter = @db.Filter::all([
    @db.Filter::pred(@db.Eq("tenant", @db.Integer(7L))),
    @db.Filter::any([
      @db.Filter::pred(@db.Eq("id", @db.Integer(2L))),
      @db.Filter::pred(@db.Ne("id", @db.Integer(8L))).negate(),
    ]),
  ])
  assert_eq(members.count_filter(conn, filter), 2L)
  let page = members.list_filter(conn, filter, limit=1, offset=1)
  assert_eq(page.map(user => user.id), [8L])
  assert_eq(
    members.update_filter(conn, [("name", @db.Text("O'Brien"))], filter),
    2,
  )
  assert_eq(
    members.count_where(conn, [@db.Eq("name", @db.Text("O'Brien"))]),
    2L,
  )
  for op in 0..<5 {
    let rejected = try {
      match op {
        0 => ignore(members.list_filter(conn, filter, limit=-1))
        1 => ignore(members.count_filter(conn, @db.Filter::all([])))
        2 =>
          ignore(
            members.update_filter(conn, [("tenant", @db.Integer(8L))], filter),
          )
        3 =>
          ignore(
            members.update_filter(
              conn,
              [("name", @db.Null)],
              @db.Filter::any([]),
            ),
          )
        _ => ignore(members.delete_filter(conn, @db.Filter::any([]).negate()))
      }
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(members.delete_filter(conn, filter), 2)
  assert_eq(members.delete_filter(conn, filter), 0)
  assert_eq(members.list(conn).map(user => user.id), [1L, 4L])
}
