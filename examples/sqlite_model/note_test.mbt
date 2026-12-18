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
  let conn = @db.Conn::open(path~)
  defer conn.close()
  let table = @db.Table::from_schema(@sqlite_model.Note::table_schema())
  let before = table.find(conn, @db.Integer(1L)).unwrap()
  assert_eq(before.field_body, "from python")
  assert_eq(before.field_payload, None)
  let id = table.insert(conn, [
    ("body", @db.Text("from moonbit")),
    ("payload", @db.Blob(b"\x00\xff")),
  ])
  assert_eq(id, 2L)
  assert_eq(
    table.find(conn, @db.Integer(id)).unwrap().field_payload,
    Some(b"\x00\xff"),
  )
}
