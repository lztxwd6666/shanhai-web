///|
fn batch_profiles(
  columns~ : Array[String] = ["name", "note"],
) -> PgTable[String] raise PgError {
  PgTable::new(name="profiles", id_column="id", columns~, decode=row => {
    @db.row_text(row, "name")
  })
}

///|
async test "update_many checks every key and declared SET shape before I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let profiles = batch_profiles(columns=["id", "ID", "name", "note"])
  let name = ("name", @db.Text("A"))
  let note = ("note", @db.Null)
  for
    rows in [
      [],
      [(1L, [])],
      [(1L, [name]), (1L, [name])],
      [(1L, [("id", @db.Integer(2L))])],
      [(1L, [("ID", @db.Integer(2L))])],
      [(1L, [("other", @db.Null)])],
      [(1L, [name, name])],
      [(1L, [name]), (2L, [name, note])],
      [(1L, [name, note]), (2L, [note, name])],
      [(1L, [name]), (2L, [("other", @db.Null)])],
    ] {
    let invalid = try {
      ignore(profiles.update_many(conn, rows))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
async test "update_many rolls back a missing middle key or a nonunique guard" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE profiles (id int, name text, note text)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO profiles(id, name) VALUES (1, 'A'), (2, 'B'), (3, 'C'), (3, 'D')",
    ),
  )
  let profiles = batch_profiles()
  let change = [("name", @db.Text("changed"))]
  for ids in [[1L, 9L, 2L], [1L, 3L]] {
    let failed = try {
      ignore(profiles.update_many(conn, ids.map(id => (id, change))))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_eq(
      profiles.count_where(conn, [@db.Eq("name", @db.Text("changed"))]),
      0L,
    )
    assert_true(failed)
  }
}

///|
async test "update_many preserves an outer transaction after a conflict and binds by key" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE profiles (id INTEGER PRIMARY KEY, name TEXT UNIQUE, note TEXT)",
    ),
  )
  ignore(
    conn.execute("INSERT INTO profiles(id, name) VALUES (1, 'A'), (2, 'B')"),
  )
  let profiles = batch_profiles()
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO profiles(id, name) VALUES (3, 'outer')"))
    let conflict = try {
      ignore(
        profiles.update_many(c, [
          (1L, [("name", @db.Text("partial"))]),
          (2L, [("name", @db.Text("outer"))]),
        ]),
      )
      false
    } catch {
      PgError::Server(code~, ..) => code == "23505"
      _ => false
    }
    assert_true(conflict)
    assert_eq(profiles.list(c), ["A", "B", "outer"])
    assert_eq(
      profiles.update_many(c, [
        (2L, [("name", @db.Text("山海")), ("note", @db.Null)]),
        (1L, [("name", @db.Text("O'Brien")), ("note", @db.Text("ok"))]),
      ]),
      2,
    )
  })
  assert_eq(profiles.list(conn), ["O'Brien", "山海", "outer"])
  assert_eq(profiles.count_where(conn, [@db.IsNull("note")]), 2L)
}
