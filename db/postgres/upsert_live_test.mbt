///|
async fn check_invalid_upserts(
  c : Conn,
  users : PgTable[String],
  first : Array[(String, @db.Value)],
) -> Unit {
  for
    (row, action) in [
      (first, @db.UpdateColumns(["id"])),
      (first, @db.UpdateColumns(["missing"])),
      ([("id", @db.Text("other")), ("hidden", @db.Integer(1L))], @db.DoNothing),
    ] {
    let rejected = try {
      ignore(users.upsert(c, row, action~))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "PgTable binds one upsert with an explicit key, no-op or selected updates" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE excluded (id text PRIMARY KEY, name text, note text, hidden text)",
    ),
  )
  let users = PgTable::new(
    name="excluded",
    id_column="id",
    columns=["id", "name", "note"],
    decode=row => @db.row_text(row, "name"),
  )
  let first = [
    ("id", @db.Text("a'1")),
    ("name", @db.Text("Ada")),
    ("note", @db.Text("retain")),
  ]
  let next = [
    ("id", @db.Text("a'1")),
    ("name", @db.Text("山海")),
    ("note", @db.Null),
  ]
  conn.transaction(async fn(c) {
    check_invalid_upserts(c, users, first)
    assert_eq(users.count(c), 0L)
    assert_eq(users.upsert(c, first, action=@db.UpdateColumns(["name"])), 1)
    assert_eq(users.upsert(c, next, action=@db.DoNothing), 0)
    assert_eq(users.list(c), ["Ada"])
    assert_eq(users.upsert(c, next, action=@db.UpdateColumns(["name"])), 1)
    assert_eq(users.list(c), ["山海"])
    assert_eq(users.count_where(c, [@db.Eq("note", @db.Text("retain"))]), 1L)
    assert_eq(users.upsert(c, next, action=@db.UpdateColumns(["note"])), 1)
    assert_eq(users.count_where(c, [@db.IsNull("note")]), 1L)
  })
}
