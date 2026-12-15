///|
async test "PostgreSQL extended writes return each updated or deleted row exactly once" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE docs (id int PRIMARY KEY, name text, revision int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO docs VALUES (1, 'Ada', 1), (2, 'Ben', 1), (3, 'Else', 0)",
    ),
  )
  let edit = @db.Update::new("docs")
    .set("name", @db.Text("O'Brien"))
    .set("revision", @db.Integer(2L))
    .where_eq("revision", @db.Integer(1L))
    .returning_columns(["id", "name", "revision"])
    .to_sql(style=@db.Dollar)
  let bindings = params_of(edit.params)
  let rows = conn.query_rows(edit.text, bindings)
  assert_eq(rows.length(), 2)
  for row in rows {
    assert_eq(@db.row_text(row, "name"), Some("O'Brien"))
    assert_eq(@db.row_int(row, "revision"), Some(2L))
  }
  assert_eq(conn.query_rows(edit.text, bindings).length(), 0)
  let del = @db.Delete::new("docs")
    .where_eq("revision", @db.Integer(2L))
    .returning("id")
    .to_sql(style=@db.Dollar)
  let ids = conn
    .query_rows(del.text, params_of(del.params))
    .map(row => @db.row_int(row, "id"))
  assert_eq(ids.length(), 2)
  assert_true(ids.contains(Some(1L)) && ids.contains(Some(2L)))
  assert_eq(conn.query_rows(del.text, params_of(del.params)).length(), 0)
  assert_eq(conn.query("SELECT name FROM docs"), [[Some("Else")]])
}
