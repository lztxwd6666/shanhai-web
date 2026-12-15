///|
test "SQLite typed assignments and general builders keep long SQL write names" {
  let conn = Conn::memory()
  defer conn.close()
  let name = "c".repeat(64)
  conn.exec(
    "CREATE TABLE docs (id int PRIMARY KEY, " +
    name +
    " TEXT); INSERT INTO docs VALUES (1,'old')",
  )
  let docs = Table::new(name="docs", id_column="id", columns=[name], decode=row => {
    row_text(row, name)
  })
  assert_eq(docs.update(conn, @db.Integer(1L), [(name, @db.Text("new"))]), 1L)
  assert_eq(docs.find(conn, @db.Integer(1L)), Some("new"))
  let low_level = Update::new("docs")
    .set(name, @db.Text("bound"))
    .where_eq("id", @db.Integer(1L))
    .to_sql(style=Dollar)
  assert_eq(low_level.text, "UPDATE docs SET " + name + " = $1 WHERE id = $2")
}
