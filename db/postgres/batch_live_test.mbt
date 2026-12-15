///|
async test "PostgreSQL typed batch binds values and recovers after a middle-row conflict" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE members (id serial PRIMARY KEY, name text UNIQUE, note text)",
    ),
  )
  let users = PgTable::new(
    name="members",
    id_column="id",
    columns=["id", "name"],
    decode=decode_pg_user,
  )
  let rejected = try {
    ignore(users.insert_many(conn, [[("note", @db.Text("hidden"))]]))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
  conn.transaction(async fn(c) {
    ignore(users.insert(c, [("name", @db.Text("Ada"))]))
    let code = try {
      ignore(
        users.insert_many(c, [
          [("name", @db.Text("partial"))],
          [("name", @db.Text("Ada"))],
          [("name", @db.Text("last"))],
        ]),
      )
      ""
    } catch {
      PgError::Server(code~, ..) => code
      _ => "wrong error"
    }
    assert_eq(code, "23505")
    assert_eq(users.count(c), 1L)
    assert_eq(
      users.insert_many(c, [
        [("name", @db.Text("O'Brien"))],
        [("name", @db.Text("山海"))],
      ]),
      2,
    )
  })
  assert_eq(users.insert_many(conn, [[("name", @db.Text("Ben"))]]), 1)
  assert_eq(users.list(conn).map(user => user.name), [
    "Ada", "O'Brien", "山海", "Ben",
  ])
}
