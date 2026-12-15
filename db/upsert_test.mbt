///|
test "upsert binds one row once and updates only the selected columns" {
  let values = [
    ("name", @db.Text("O'Brien")),
    ("id", @db.Integer(8L)),
    ("note", @db.Null),
  ]
  let update = @db.UpdateColumns(["note", "name"])
  let sqlite = Insert::upsert_sql(
    "main.users",
    values,
    id_column="id",
    action=update,
  )
  assert_eq(
    sqlite.text,
    "INSERT OR ABORT INTO main.users AS upsert_target (name, id, note) VALUES (?, ?, ?) ON CONFLICT (id) DO UPDATE SET note = excluded.note, name = excluded.name",
  )
  let pg = Insert::upsert_sql(
    "public.users",
    values,
    id_column="id",
    action=DoNothing,
    style=Dollar,
  )
  assert_eq(
    pg.text,
    "INSERT INTO public.users AS upsert_target (name, id, note) VALUES ($1, $2, $3) ON CONFLICT (id) DO NOTHING",
  )
  assert_eq(pg.params, [Text("O'Brien"), Integer(8L), Null])
  assert_eq(sqlite.params, pg.params)
}

///|
test "upsert rejects invalid, ambiguous or missing keys and update targets" {
  let values = [("id", @db.Integer(1L)), ("name", @db.Text("Ada"))]
  for style in [@db.Question, @db.Dollar] {
    for
      (key, row, action) in [
        ("id", [], @db.DoNothing),
        ("id", [values[1]], @db.DoNothing),
        ("id", [("id", @db.Null)], @db.DoNothing),
        ("id", [("id", @db.Real(0.0 / 0.0))], @db.DoNothing),
        ("users.id", values, @db.DoNothing),
        ("ID", values, @db.DoNothing),
        ("id", [values[0], ("ID", @db.Integer(2L))], @db.DoNothing),
        ("id", values, @db.UpdateColumns([])),
        ("id", values, @db.UpdateColumns(["id"])),
        ("id", values, @db.UpdateColumns(["note"])),
        ("id", values, @db.UpdateColumns(["NAME"])),
        ("id", values, @db.UpdateColumns(["users.name"])),
        ("id", values, @db.UpdateColumns(["name", "name"])),
      ] {
      let rejected = try {
        ignore(Insert::upsert_sql("users", row, id_column=key, action~, style~))
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected)
    }
  }
}

///|
test "SQLite upsert distinguishes no-op and partial update even on a table named excluded" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE excluded (id INTEGER PRIMARY KEY, name TEXT, note TEXT, hidden TEXT)",
  )
  let users = Table::new(
    name="excluded",
    id_column="id",
    columns=["id", "name", "note"],
    decode=row => row_text(row, "name"),
  )
  for
    invalid in [
      [("id", @db.Real(0.0 / 0.0))],
      [("id", @db.Integer(1L)), ("hidden", @db.Text("not declared"))],
    ] {
    let rejected = try {
      ignore(users.upsert(conn, invalid, action=DoNothing))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(users.count(conn), 0L)
  let first = [
    ("id", @db.Integer(7L)),
    ("name", @db.Text("Ada")),
    ("note", @db.Text("retain")),
  ]
  let next = [
    ("id", @db.Integer(7L)),
    ("name", @db.Text("O'Brien")),
    ("note", @db.Null),
  ]
  assert_eq(users.upsert(conn, first, action=DoNothing), 1L)
  assert_eq(users.upsert(conn, next, action=DoNothing), 0L)
  assert_eq(users.list(conn), ["Ada"])
  assert_eq(users.upsert(conn, next, action=UpdateColumns(["name"])), 1L)
  assert_eq(users.list(conn), ["O'Brien"])
  assert_eq(users.count_where(conn, [Eq("note", Text("retain"))]), 1L)
}

///|
test "SQLite upsert never replaces an unrelated row on a secondary unique conflict" {
  for policy in ["REPLACE", "IGNORE"] {
    let conn = Conn::memory()
    defer conn.close()
    conn.exec(
      "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT " +
      policy +
      "); INSERT INTO users VALUES (1, 'Ada')",
    )
    let users = Table::new(
      name="users",
      id_column="id",
      columns=["id", "name"],
      decode=row => row_int(row, "id"),
    )
    let failed = try {
      ignore(
        users.upsert(
          conn,
          [("id", Integer(2L)), ("name", Text("Ada"))],
          action=DoNothing,
        ),
      )
      false
    } catch {
      DbError::Step(_) => true
      _ => false
    }
    assert_true(failed, msg=policy)
    assert_eq(users.list(conn), [1L])
  }
}
