///|
test "a superseded revision does not overwrite the note" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT NOT NULL, revision INTEGER NOT NULL)",
  )
  conn.exec("INSERT INTO notes VALUES (1, 'Draft', 1)")
  let first = update(conn, 1, { title: "Keep this", revision: 1, })
  guard first is Some(note) else { fail("first revision did not update") }
  assert_eq(note.revision, 2)
  assert_true(update(conn, 1, { title: "Earlier edit", revision: 1, }) is None)
  let stmt = conn.prepare("SELECT id, title, revision FROM notes WHERE id = 1")
  defer stmt.finalize()
  guard stmt.first([]) is Some(row) else { fail("note is missing") }
  let persisted = decode(row)
  assert_eq(persisted.title, "Keep this")
  assert_eq(persisted.revision, 2)
}
