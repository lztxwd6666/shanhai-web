///|
fn initialize_setting(conn : Conn, sql : String) -> String? raise DbError {
  let stmt = conn.prepare(sql)
  defer stmt.finalize()
  stmt.first([]).unwrap().at(0).unwrap().as_text()
}

///|
test "SQLite memory and temporary database initialization preserves native modes" {
  for (path, expected) in [(":memory:", "memory"), ("", "delete")] {
    let conn = Conn::open(path~)
    defer conn.close()
    assert_eq(
      initialize_setting(conn, "PRAGMA main.journal_mode"),
      Some(expected),
    )
    assert_eq(initialize_setting(conn, "PRAGMA foreign_keys"), Some("1"))
    assert_eq(initialize_setting(conn, "PRAGMA synchronous"), Some("1"))
    conn.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
    conn.transaction(tx => tx.exec("INSERT INTO notes VALUES (7)"))
    assert_eq(initialize_setting(conn, "SELECT id FROM notes"), Some("7"))
  }
}
