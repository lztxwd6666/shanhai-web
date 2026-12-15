///|
test "batch insert binds in row order and checks shape before rendering" {
  let first = [("name", @db.Text("O'Brien")), ("note", @db.Null)]
  let second = [("name", @db.Text("山海")), ("note", @db.Text("x"))]
  let batch = [first, second]
  let sqlite = Insert::batch_sql("main.users", batch)
  assert_eq(
    sqlite.text,
    "INSERT INTO main.users (name, note) VALUES (?, ?), (?, ?)",
  )
  let pg = Insert::batch_sql("public.users", batch, style=Dollar)
  assert_eq(
    pg.text,
    "INSERT INTO public.users (name, note) VALUES ($1, $2), ($3, $4)",
  )
  assert_eq(pg.params, [Text("O'Brien"), Null, Text("山海"), Text("x")])
  assert_eq(sqlite.params, pg.params)
  for
    rows in [
      [],
      [[]],
      [first, [("name", @db.Null)]],
      [first, [second[1], second[0]]],
      [first, [second[0], ("other", @db.Text("oops"))]],
      [[("name", @db.Null), ("NAME", @db.Null)]],
      [[("users.name", @db.Null)]],
    ] {
    let invalid = try {
      ignore(Insert::batch_sql("users", rows))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "batch insert checks bind budgets before materializing rows" {
  let row = [("id", @db.Integer(7L))]
  let at_limit = Insert::batch_sql("users", Array::make(999, row))
  assert_eq(at_limit.params.length(), 999)
  let pg = Insert::batch_sql("users", Array::make(65535, row), style=Dollar)
  assert_eq(pg.params.length(), 65535)
  assert_true(pg.text.has_suffix("($65535)"))
  for (style, count) in [(@db.Question, 1000), (@db.Dollar, 65536)] {
    let invalid = try {
      ignore(Insert::batch_sql("users", Array::make(count, row), style~))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "SQLite typed batch rejects undeclared assignments and restores partial FAIL or IGNORE writes" {
  for policy in ["FAIL", "IGNORE"] {
    let conn = Conn::memory()
    defer conn.close()
    conn.exec(
      "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT " +
      policy +
      ", note TEXT)",
    )
    let users = Table::new(
      name="users",
      id_column="id",
      columns=["id", "name"],
      decode=row => row_text(row, "name"),
    )
    let rejected = try {
      ignore(users.insert_many(conn, [[("note", Text("hidden"))]]))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
    conn.transaction(fn(c) -> Unit raise {
      ignore(users.insert(c, [("name", Text("Ada"))]))
      let failed = try {
        ignore(
          users.insert_many(c, [
            [("name", Text("partial"))],
            [("name", Text("Ada"))],
            [("name", Text("last"))],
          ]),
        )
        false
      } catch {
        DbError::Step(_) => true
        _ => false
      }
      assert_true(failed, msg=policy)
      assert_eq(users.list(c), ["Ada"])
      assert_eq(
        users.insert_many(c, [
          [("name", Text("O'Brien"))],
          [("name", Text("山海"))],
        ]),
        2L,
      )
    })
    assert_eq(users.list(conn), ["Ada", "O'Brien", "山海"])
  }
}

///|
test "SQLite standalone batch leaves no rows on a late FAIL conflict" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE items (id INTEGER PRIMARY KEY ON CONFLICT FAIL, note TEXT)",
  )
  let items = Table::new(name="items", id_column="id", columns=["id", "note"], decode=row => {
    row_int(row, "id")
  })
  let row = [("id", @db.Integer(1L)), ("note", @db.Null)]
  let failed = try {
    ignore(items.insert_many(conn, [row, row]))
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    _ => false
  }
  assert_true(failed)
  assert_eq(items.count(conn), 0L)
  assert_eq(items.insert_many(conn, [row]), 1L)
  assert_eq(items.count_where(conn, [IsNull("note")]), 1L)
}
