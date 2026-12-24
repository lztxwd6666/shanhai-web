///|
test "SQLite view generator exposes a nullable decoder and no writable factory" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE samples (id INTEGER PRIMARY KEY, value REAL NOT NULL, payload BLOB) STRICT;" +
    "CREATE VIEW catalog AS SELECT id AS sample_id, value, payload FROM samples;",
  )
  let name = @codegen.RowTypeName::parse("SampleView").unwrap()
  let actual = @sqlite_codegen.render_view_source(conn, name, view="catalog")
  let columns : Array[@codegen.ColumnSpec] = [
    { name: "sample_id", kind: Integer, nullable: true, },
    { name: "value", kind: Real, nullable: true, },
    { name: "payload", kind: Blob, nullable: true, },
  ]
  assert_eq(actual, @codegen.render_row_model_source(name, columns[:]))
  assert_true(actual.contains("field_value : Double?\n"))
  assert_true(actual.contains("field_payload : Bytes?\n"))
  assert_false(actual.contains("::table_schema()"))
  assert_false(actual.contains("::composite_table()"))
}

///|
test "SQLite view codegen refuses literal labels which a bare projection cannot read" {
  let name = @codegen.RowTypeName::parse("SampleView").unwrap()
  for label in ["null", "current_date", "current_time", "current_timestamp"] {
    let conn = @db.Conn::memory()
    defer conn.close()
    conn.exec(
      "CREATE TABLE samples (id INTEGER PRIMARY KEY, \"\{label}\" TEXT) STRICT;" +
      "CREATE VIEW reading AS SELECT id, samples.\"\{label}\" FROM samples;",
    )
    let rejected = try {
      ignore(@sqlite_codegen.render_view_source(conn, name, view="reading"))
      false
    } catch {
      @sqlite_codegen.UnsupportedColumn(column) if column == label => true
      error => raise error
    }
    assert_true(rejected)
  }
}
