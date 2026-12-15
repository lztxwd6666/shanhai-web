///|
async test "PostgreSQL reuses a caller's order selection without retargeting a built update" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE orders (id int PRIMARY KEY, state text NOT NULL)",
    ),
  )
  for id in [1L, 2L, 3L] {
    ignore(
      conn.execute_params("INSERT INTO orders VALUES ($1, $2)", [
        Int(id),
        Text("pending"),
      ]),
    )
  }
  let selection = [@db.Integer(1L), @db.Integer(2L)]
  let chosen = @db.In("id", selection)
  let page = @db.Select::new("orders")
    .columns(["id"])
    .where_pred(chosen)
    .order_by("id", @db.Asc)
  let pack = @db.Update::new("orders")
    .set("state", @db.Text("packed"))
    .where_pred(chosen)
  selection.clear()
  selection.push(@db.Integer(3L))
  let next = @db.Select::new("orders").columns(["id"]).where_pred(chosen)
  let sql = pack.to_sql(style=@db.Dollar)
  let changed = conn.execute_params(sql.text, params_of(sql.params))
  let picked = pg_join_rows(conn, page.to_sql(style=@db.Dollar)).map(row => {
    @db.row_int(row, "id")
  })
  let reused = pg_join_rows(conn, next.to_sql(style=@db.Dollar)).map(row => {
    @db.row_int(row, "id")
  })
  let rows = pg_join_rows(
    conn,
    @db.Select::new("orders")
    .where_eq("state", @db.Text("packed"))
    .order_by("id", @db.Asc)
    .to_sql(style=@db.Dollar),
  )
  assert_eq(
    (picked, changed, rows.map(row => @db.row_int(row, "id")), reused),
    ([Some(1L), Some(2L)], 2, [Some(1L), Some(2L)], [Some(3L)]),
  )
}
