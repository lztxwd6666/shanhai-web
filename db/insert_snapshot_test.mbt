///|
test "SQLite insert builder captures rows when the caller reuses its buffer" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sensors (id INTEGER PRIMARY KEY, reading TEXT)")
  let buffer : Array[Value] = [Integer(1L), Text("north")]
  let insert = Insert::new("sensors").set(["id", "reading"], buffer)
  buffer[0] = Integer(2L)
  buffer[1] = Text("south")
  let batch = insert.row(buffer)
  buffer[0] = Integer(3L)
  buffer[1] = Text("east")
  let sql = batch.to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  let select = conn.prepare("SELECT id, reading FROM sensors ORDER BY id")
  defer select.finalize()
  assert_eq(select.all([]).map(row => row.values()), [
    [Integer(1L), Text("north")],
    [Integer(2L), Text("south")],
  ])
}

///|
test "insert set captures initial columns and values before rendering" {
  let columns = ["id"]
  let values : Array[Value] = [Integer(1L)]
  let insert = Insert::new("sensors").set(columns, values)
  columns[0] = "reading"
  values[0] = Integer(2L)
  let sql = insert.to_sql(style=Dollar)
  assert_eq(sql.params, [Integer(1L)])
  assert_eq(sql.text, "INSERT INTO sensors (id) VALUES ($1)")
}

///|
test "insert row captures appended values without changing its base" {
  let base = Insert::new("sensors").set(["id"], [Integer(1L)])
  let values : Array[Value] = [Integer(2L)]
  let batch = base.row(values)
  values[0] = Integer(3L)
  assert_eq(base.to_sql().params, [Integer(1L)])
  assert_eq(batch.to_sql().params, [Integer(1L), Integer(2L)])
}
