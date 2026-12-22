///|
test "generated schema inserts and decodes a strict SQLite row" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL DEFAULT 'draft', payload BLOB) STRICT",
  )
  let table = @db.Table::from_schema(@sqlite_model.Note::table_schema())
  let id = table.insert(conn, [])
  let note = table.find(conn, @db.Integer(id)).unwrap()
  assert_eq(note.field_id, id)
  assert_eq(note.field_body, "draft")
  assert_eq(note.field_payload, None)
  let bytes = b"\x00\xff"
  let id = table.insert(conn, [
    ("body", @db.Text("saved")),
    ("payload", @db.Blob(bytes)),
  ])
  let note = table.find(conn, @db.Integer(id)).unwrap()
  assert_eq(note.field_body, "saved")
  assert_eq(note.field_payload, Some(bytes))
}

///|
test "generated model reads and writes the external disposable fixture" {
  guard @env.get_env_var("SHANHAI_SQLITE_MODEL_FIXTURE") is Some(path) else {
    return
  }
  let reader = @db.Conn::open_read_only(path~)
  defer reader.close()
  let rejected = try {
    reader.exec("INSERT INTO notes DEFAULT VALUES")
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
  reader.close()
  let pool = @db.Pool::new(path~, max_size=1)
  defer pool.close()
  let table = @db.Table::from_schema(@sqlite_model.Note::table_schema())
  let saved : Result[Int64, String] = pool.transaction_decide(conn => {
    let before = table.find(conn, @db.Integer(1L)).unwrap()
    assert_eq(before.field_body, "from python")
    assert_eq(before.field_payload, Some(b""))
    let id = table.insert(conn, [
      ("body", @db.Text("from moonbit")),
      ("payload", @db.Blob(b"\x00\xff")),
    ])
    @db.Commit(Ok(id))
  })
  assert_eq(saved, Ok(2L))
  let declined : Result[Int64, String] = pool.transaction_decide(conn => {
    assert_eq(
      table.update(conn, @db.Integer(1L), [
        ("body", @db.Text("rollback this update")),
      ]),
      1L,
    )
    ignore(table.insert(conn, [("body", @db.Text("rollback this insert"))]))
    @db.Rollback(Err("declined"))
  })
  assert_eq(declined, Err("declined"))
  pool.run(conn => {
    let found = table.find(conn, @db.Integer(2L)).unwrap()
    assert_eq(found.field_payload, Some(b"\x00\xff"))
    check_nullable_payloads(conn, table)
    check_main_with_scratch(conn, table)
  })
}

///|
fn check_nullable_payloads(
  conn : @db.Conn,
  table : @db.Table[@sqlite_model.Note],
) -> Unit raise {
  let default_id = table.insert(conn, [])
  let default_row = table.find(conn, @db.Integer(default_id)).unwrap()
  assert_eq(default_row.field_body, "draft")
  assert_eq(default_row.field_payload, Some(b""))
  let null_id = table.insert(conn, [
    ("body", @db.Text("explicit null")),
    ("payload", @db.Null),
  ])
  let empty_id = table.insert(conn, [
    ("body", @db.Text("explicit empty")),
    ("payload", @db.Blob(b"")),
  ])
  assert_eq(table.find(conn, @db.Integer(null_id)).unwrap().field_payload, None)
  assert_eq(
    table.find(conn, @db.Integer(empty_id)).unwrap().field_payload,
    Some(b""),
  )
}

///|
fn check_main_with_scratch(
  conn : @db.Conn,
  table : @db.Table[@sqlite_model.Note],
) -> Unit raise {
  conn.exec("CREATE TEMP TABLE notes (scratch TEXT NOT NULL) STRICT")
  conn.exec("INSERT INTO temp.notes VALUES ('scratch only')")
  let original = table.find(conn, @db.Integer(2L)).unwrap()
  assert_eq(original.field_body, "from moonbit")
  assert_eq(
    table.update(conn, @db.Integer(2L), [
      ("body", @db.Text("from moonbit revised")),
    ]),
    1L,
  )
  let stored = table.find(conn, @db.Integer(2L)).unwrap()
  assert_eq(stored.field_body, "from moonbit revised")
  assert_eq(stored.field_payload, Some(b"\x00\xff"))
  let stmt = conn.prepare("SELECT scratch FROM temp.notes")
  defer stmt.finalize()
  let scratch = stmt.all([])
  assert_eq(scratch.length(), 1)
  assert_eq(@db.row_text(scratch[0], "scratch"), Some("scratch only"))
}
