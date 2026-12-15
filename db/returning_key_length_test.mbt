///|
test "keyed RETURNING rejects only PostgreSQL keys beyond the identifier boundary" {
  let edge = "k".repeat(63)
  let update = [("name", @db.Text("O'Brien"))]
  for style in [@db.Question, @db.Dollar] {
    for key in [edge, edge + "x"] {
      for remove in [false, true] {
        let rendered = try {
          let sql = if remove {
            Delete::key_returning_sql(
              "items",
              key,
              @db.Integer(7L),
              ["name"],
              style~,
            )
          } else {
            Update::key_returning_sql(
              "items",
              key,
              @db.Integer(7L),
              update,
              ["name"],
              style~,
            )
          }
          assert_true(sql.text.contains("WHERE " + key + " = "))
          assert_eq(sql.params[sql.params.length() - 1], @db.Integer(7L))
          true
        } catch {
          DbError::Invalid(message) => {
            assert_true(message.contains("63 bytes"))
            false
          }
          e => raise e
        }
        assert_eq(rendered, style is Question || key.length() == 63)
      }
    }
  }
}

///|
test "SQLite keyed writes keep long key identifiers" {
  let conn = Conn::memory()
  defer conn.close()
  let key = "k".repeat(64)
  conn.exec(
    "CREATE TABLE items (" +
    key +
    " int PRIMARY KEY, name text); INSERT INTO items VALUES (7,'old')",
  )
  let items = Table::new(name="items", id_column=key, columns=["name"], decode=row => {
    row_text(row, "name")
  })
  assert_eq(
    items.update_get(conn, @db.Integer(7L), [("name", @db.Text("new"))]),
    Some("new"),
  )
  assert_eq(items.delete_get(conn, @db.Integer(7L)), Some("new"))
  assert_eq(items.count(conn), 0L)
}
