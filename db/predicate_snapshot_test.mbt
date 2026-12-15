///|
test "SQLite reuses a caller's order selection without retargeting a built update" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMP TABLE orders (id int PRIMARY KEY, state text NOT NULL)",
  )
  let insert = conn.prepare("INSERT INTO orders VALUES (?, ?)")
  defer insert.finalize()
  for id in [1L, 2L, 3L] {
    insert.execute([@db.Integer(id), @db.Text("pending")])
  }
  let selection = [@db.Integer(1L), @db.Integer(2L)]
  let chosen = @db.In("id", selection)
  let page = Select::new("orders")
    .columns(["id"])
    .where_pred(chosen)
    .order_by("id", Asc)
  let pack = Update::new("orders")
    .set("state", @db.Text("packed"))
    .where_pred(chosen)
  selection.clear()
  selection.push(@db.Integer(3L))
  let next = Select::new("orders").columns(["id"]).where_pred(chosen)
  let sql = pack.to_sql()
  let write = conn.prepare(sql.text)
  defer write.finalize()
  write.execute(sql.params)
  let changed = conn.changes()
  let picked = sqlite_join_rows(conn, page.to_sql()).map(row => {
    row_int(row, "id")
  })
  let reused = sqlite_join_rows(conn, next.to_sql()).map(row => {
    row_int(row, "id")
  })
  let rows = sqlite_join_rows(
    conn,
    Select::new("orders")
    .where_eq("state", @db.Text("packed"))
    .order_by("id", Asc)
    .to_sql(),
  )
  assert_eq(
    (picked, changed, rows.map(row => row_int(row, "id")), reused),
    ([Some(1L), Some(2L)], 2L, [Some(1L), Some(2L)], [Some(3L)]),
  )
}
