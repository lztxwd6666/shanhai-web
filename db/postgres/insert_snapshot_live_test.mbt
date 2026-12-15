///|
async test "PostgreSQL insert retains the original column and row buffers" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE sensors (id bigint PRIMARY KEY, reading text, label text)",
    ),
  )
  let columns = ["id", "reading"]
  let reading : Array[@db.Value] = [@db.Integer(1L), @db.Text("north")]
  let first = @db.Insert::new("sensors").set(columns, reading)
  columns[1] = "label"
  reading[0] = @db.Integer(2L)
  reading[1] = @db.Text("south")
  let batch = first.row(reading)
  reading[0] = @db.Integer(3L)
  reading[1] = @db.Text("east")
  let sql = batch.to_sql(style=@db.Dollar)
  assert_eq(conn.execute_params(sql.text, params_of(sql.params)), 2)
  assert_eq(conn.query("SELECT id, reading, label FROM sensors ORDER BY id"), [
    [Some("1"), Some("north"), None],
    [Some("2"), Some("south"), None],
  ])
}
