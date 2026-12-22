///|
test "render main model despite a scratch table on a disposable connection" {
  guard @env.get_env_var("SHANHAI_SQLITE_MODEL_FIXTURE") is Some(path) else {
    return
  }
  let expected = file_model(path, "notes", "Note")
  let conn = @db.Conn::open_read_only(path~)
  defer conn.close()
  conn.exec("CREATE TEMP TABLE notes (scratch TEXT NOT NULL) STRICT")
  assert_eq(table_model(conn, "notes", "Note"), expected)
}
