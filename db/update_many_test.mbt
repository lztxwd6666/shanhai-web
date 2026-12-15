///|
fn batch_profiles(
  columns~ : Array[String] = ["name", "note"],
) -> Table[String] raise DbError {
  Table::new(name="profiles", id_column="id", columns~, decode=row => {
    @db.row_text(row, "name")
  })
}

///|
test "update_many checks every key and declared SET shape before I/O" {
  let conn = Conn::memory()
  conn.close()
  let profiles = batch_profiles(columns=[
    "id", "ID", "name", "note", "oid", "_rowid_", "ROWID",
  ])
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
      [(1L, [("oid", @db.Null)])],
      [(1L, [("_rowid_", @db.Null)])],
      [(1L, [("ROWID", @db.Null)])],
    ] {
    let invalid = try {
      ignore(profiles.update_many(conn, rows))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "update_many rolls back a missing middle key or a nonunique guard" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TEMPORARY TABLE profiles (id int, name text, note text)")
  conn.exec(
    "INSERT INTO profiles(id, name) VALUES (1, 'A'), (2, 'B'), (3, 'C'), (3, 'D')",
  )
  let profiles = batch_profiles()
  let change = [("name", @db.Text("changed"))]
  for ids in [[1L, 9L, 2L], [1L, 3L]] {
    let failed = try {
      ignore(profiles.update_many(conn, ids.map(id => (id, change))))
      false
    } catch {
      DbError::Step(_) => true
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
test "update_many preserves an outer transaction after a conflict and binds by key" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE profiles (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT ROLLBACK, note TEXT)",
  )
  conn.exec("INSERT INTO profiles(id, name) VALUES (1, 'A'), (2, 'B')")
  let profiles = batch_profiles()
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO profiles(id, name) VALUES (3, 'outer')")
    let conflict = try {
      ignore(
        profiles.update_many(c, [
          (1L, [("name", @db.Text("partial"))]),
          (2L, [("name", @db.Text("outer"))]),
        ]),
      )
      false
    } catch {
      DbError::Step(message) => message.contains("UNIQUE")
      _ => false
    }
    assert_true(conflict)
    assert_eq(profiles.list(c), ["A", "B", "outer"])
    assert_eq(
      profiles.update_many(c, [
        (2L, [("name", @db.Text("山海")), ("note", @db.Null)]),
        (1L, [("name", @db.Text("O'Brien")), ("note", @db.Text("ok"))]),
      ]),
      2L,
    )
  })
  assert_eq(profiles.list(conn), ["O'Brien", "山海", "outer"])
  assert_eq(profiles.count_where(conn, [@db.IsNull("note")]), 2L)
}

///|
test "batch update binds key last, reuses SQL and snapshots assignments" {
  let first = [("name", @db.Text("A")), ("note", @db.Null)]
  let second = [("name", @db.Text("B")), ("note", @db.Text("ok"))]
  let rows = [(2L, first), (1L, second)]
  let sqlite = Update::batch_sql("main.profiles", rows, id_column="id")
  let pg = Update::batch_sql(
    "public.profiles",
    rows,
    id_column="id",
    style=Dollar,
  )
  first[0] = ("id", Integer(8L))
  second[0] = ("name", Text("later"))
  rows[1] = (7L, first)
  assert_eq(
    sqlite[0].text,
    "UPDATE OR ABORT main.profiles SET name = ?, note = ? WHERE id = ?",
  )
  assert_eq(sqlite[1].text, sqlite[0].text)
  assert_eq(
    pg[0].text,
    "UPDATE public.profiles SET name = $1, note = $2 WHERE id = $3",
  )
  assert_eq(pg[1].text, pg[0].text)
  for batch in [sqlite, pg] {
    assert_eq(batch[0].params, [Text("A"), Null, Integer(2L)])
    assert_eq(batch[1].params, [Text("B"), Text("ok"), Integer(1L)])
  }
}

///|
test "batch update rejects malformed or truncated keys, columns and excessive bind counts" {
  let long = "kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk"
  let name = ("name", @db.Null)
  for
    (id, changes) in [
      ("profiles.id", [name]),
      ("id", [("profiles.name", @db.Null)]),
      (long, [name]),
      ("id", [(long, @db.Null)]),
      ("id", [name, ("NAME", @db.Null)]),
    ] {
    let invalid = try {
      ignore(
        Update::batch_sql(
          "profiles",
          [(1L, changes)],
          id_column=id,
          style=Dollar,
        ),
      )
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
  for (style, limit) in [(@db.Question, 999), (@db.Dollar, 65535)] {
    let too_wide = try {
      ignore(
        Update::batch_sql(
          "profiles",
          [(1L, Array::make(limit, name))],
          id_column="id",
          style~,
        ),
      )
      false
    } catch {
      DbError::Invalid(message) => message.contains("parameter limit")
      _ => false
    }
    assert_true(too_wide)
  }
}
