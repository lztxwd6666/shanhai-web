///|
test "STRICT model key nullability follows rowid aliases and indexed primary keys" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE inline_id (body TEXT NOT NULL, id INTEGER PRIMARY KEY, payload BLOB) STRICT;" +
    "CREATE TABLE table_desc (body TEXT NOT NULL, id INTEGER, payload BLOB, PRIMARY KEY(id DESC)) STRICT;" +
    "CREATE TABLE inline_desc (body TEXT NOT NULL, id INTEGER PRIMARY KEY DESC, payload BLOB) STRICT;" +
    "CREATE TABLE external_id (body TEXT NOT NULL, id INTEGER PRIMARY KEY, payload BLOB) STRICT, WITHOUT ROWID;",
  )
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  let columns : Array[@codegen.ColumnSpec] = [
    { name: "body", kind: Text, nullable: false, },
    { name: "id", kind: Integer, nullable: false, },
    { name: "payload", kind: Blob, nullable: true, },
  ]
  for
    (table, rowid_alias) in [
      ("inline_id", true),
      ("table_desc", true),
      ("inline_desc", false),
      ("external_id", false),
    ] {
    // In a STRICT table SQLite guarantees a non-NULL key in all four
    // forms, but the first two rely on their special rowid behavior.
    let source = @sqlite_codegen.render_table_source(conn, name, table~)
    let expected = @codegen.render_table_model_source(
      name,
      table="main." + table,
      key="id",
      columns[:],
    )
    assert_eq(source, expected)

    // Verify that the catalog distinction corresponds to a real insert:
    // only those two rowid-alias forms synthesize the omitted key.
    let stmt = conn.prepare(
      "INSERT INTO " + table + " (body) VALUES (?) RETURNING id, payload",
    )
    defer stmt.finalize()
    if rowid_alias {
      guard stmt.first([@db.Text("note")]) is Some(row) else {
        fail("expected an allocated rowid")
      }
      assert_eq(row.at(0), Some(@db.Integer(1L)))
      assert_eq(row.at(1), Some(@db.Null))
    } else {
      let needs_key = try {
        ignore(stmt.first([@db.Text("note")]))
        false
      } catch {
        @db.DbError::Step(message) => message.contains("NOT NULL")
        e => raise e
      }
      assert_true(needs_key)
      let explicit = conn.prepare(
        "INSERT INTO " +
        table +
        " (body, id, payload) VALUES (?, ?, ?) RETURNING id, payload",
      )
      defer explicit.finalize()
      guard explicit.first([@db.Text("note"), @db.Integer(7L), @db.Blob(b"")])
        is Some(row) else {
        fail("expected a row with its supplied key")
      }
      assert_eq(row.at(0), Some(@db.Integer(7L)))
      assert_eq(row.at(1), Some(@db.Blob(b"")))
    }
  }
}
