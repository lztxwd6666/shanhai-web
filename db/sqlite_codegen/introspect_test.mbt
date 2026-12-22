///|
test "reject unsupported schemas before source generation" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE legacy (id TEXT PRIMARY KEY)")
  conn.exec(
    "CREATE TABLE computed (id INTEGER PRIMARY KEY, size ANY AS (1)) STRICT",
  )
  conn.exec(
    "CREATE TABLE compound (id INT, item INT, PRIMARY KEY(id, item)) STRICT",
  )
  conn.exec("CREATE TEMP TABLE temp_only (id INTEGER PRIMARY KEY) STRICT")
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  for table in ["legacy", "computed", "compound", "temp_only"] {
    let rejected = try {
      ignore(@sqlite_codegen.render_table_source(conn, name, table~))
      false
    } catch {
      @sqlite_codegen.UnsupportedTable(_) if table == "legacy" ||
        table == "temp_only" => true
      @sqlite_codegen.UnsupportedColumn(_) if table == "computed" => true
      @sqlite_codegen.UnsupportedKey(_) if table == "compound" => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "SQLite codegen refuses a reserved name that requires SQL quotes" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE quoted_notes (id INTEGER PRIMARY KEY, \"select\" TEXT) STRICT",
  )
  let name = @codegen.RowTypeName::parse("QuotedNote").unwrap()
  let rejected = try {
    ignore(
      @sqlite_codegen.render_table_source(conn, name, table="quoted_notes"),
    )
    false
  } catch {
    @sqlite_codegen.UnsupportedTable("quoted_notes") => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "SQLite codegen resolves main despite an ordinary same-name TEMP table" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT",
  )
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  let expected = @sqlite_codegen.render_table_source(conn, name, table="notes")
  conn.exec("CREATE TEMP TABLE NOTES (scratch TEXT NOT NULL) STRICT")
  assert_eq(
    @sqlite_codegen.render_table_source(conn, name, table="notes"),
    expected,
  )
}
