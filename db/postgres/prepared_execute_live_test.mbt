///|
async test "prepared PostgreSQL writes return affected rows without building row results" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE prepared_stock (id integer PRIMARY KEY, quantity integer)",
    ),
  )
  ignore(conn.execute("INSERT INTO prepared_stock VALUES (1, 10), (2, 20)"))
  let sql = "UPDATE prepared_stock SET quantity = $1 WHERE id = $2 RETURNING id"
  let update = conn.prepare_query(sql)
  assert_eq(update.execute([Int(12L), Int(1L)]), 1)
  assert_eq(update.execute([Int(25L), Int(2L)]), 1)
  assert_eq(update.execute([Int(30L), Int(9L)]), 0)
  let lookup = "SELECT count(*) FROM pg_prepared_statements WHERE statement = $1"
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("1")]])
  assert_eq(conn.query("SELECT quantity FROM prepared_stock ORDER BY id"), [
    [Some("12")],
    [Some("25")],
  ])
  update.close()
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("0")]])
}
