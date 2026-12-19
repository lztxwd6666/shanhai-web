///|
test "reject unsupported schemas before source generation" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE legacy (id TEXT PRIMARY KEY)")
  conn.exec(
    "CREATE TABLE computed (id INTEGER PRIMARY KEY, size INT AS (1)) STRICT",
  )
  conn.exec(
    "CREATE TABLE compound (id INT, item INT, PRIMARY KEY(id, item)) STRICT",
  )
  conn.exec("CREATE TABLE shadowed (id INTEGER PRIMARY KEY) STRICT")
  conn.exec("CREATE TEMP TABLE SHADOWED (id INTEGER PRIMARY KEY) STRICT")
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  for table in ["legacy", "computed", "compound", "shadowed"] {
    let rejected = try {
      ignore(@sqlite_codegen.render_table_source(conn, name, table~))
      false
    } catch {
      @sqlite_codegen.UnsupportedTable(_) if table == "legacy" ||
        table == "shadowed" => true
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
