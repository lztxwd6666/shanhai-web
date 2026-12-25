///|
test "SQLite exec rejects embedded NUL before any script effects" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
  let diagnostic = try {
    conn.exec("INSERT INTO notes VALUES (1);\u{0}INSERT INTO notes VALUES (2)")
    ""
  } catch {
    DbError::Step(message) => message
    error => raise error
  }
  let read = conn.prepare("SELECT id FROM notes")
  defer read.finalize()
  assert_eq((diagnostic, read.all([]).length()), ("SQL contains a NUL byte", 0))
}

///|
test "SQLite prepare variants reject embedded NUL before compile-time effects" {
  let conn = Conn::memory()
  defer conn.close()
  for checked in [false, true] {
    conn.exec("PRAGMA foreign_keys=ON")
    let diagnostic = try {
      let sql = "PRAGMA foreign_keys=OFF;\u{0}"
      let stmt = if checked { conn.prepare_one(sql) } else { conn.prepare(sql) }
      stmt.finalize()
      ""
    } catch {
      DbError::Prepare(message) => message
      error => raise error
    }
    let pragma = conn.prepare("PRAGMA foreign_keys")
    let status = pragma.first([]).unwrap().at(0)
    pragma.finalize()
    assert_eq(
      (diagnostic, status),
      ("SQL contains a NUL byte", Some(Integer(1L))),
    )
  }
}

///|
test "SQLite bound text and blob keep embedded NUL bytes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE notes (body TEXT, payload BLOB) STRICT")
  let insert = conn.prepare("INSERT INTO notes VALUES (?, ?)")
  defer insert.finalize()
  let text : Value = Text("start\u{0}end")
  let blob : Value = Blob(b"\x00\xff\x00")
  insert.execute([text, blob])
  let read = conn.prepare("SELECT body, payload FROM notes")
  defer read.finalize()
  let row = read.first([]).unwrap()
  assert_eq((row.at(0), row.at(1)), (Some(text), Some(blob)))
}
