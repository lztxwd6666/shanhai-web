///|
async test "binary PostgreSQL UUIDs match canonical text with no loss" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT $1::uuid AS id, $2::uuid AS absent"
  let input : Param = Text("{01234567-89AB-CDEF-80FF-000102030405}")
  let expected = [@db.Text("01234567-89ab-cdef-80ff-000102030405"), @db.Null]
  assert_eq(conn.query_rows(sql, [input, Null])[0].values(), expected)
  assert_eq(conn.query_rows_binary(sql, [input, Null])[0].values(), expected)
  let stmt = conn.prepare_query(sql)
  let zero = "00000000-0000-0000-0000-000000000000"
  assert_eq(stmt.query_rows_binary([Text(zero), Null])[0].values(), [
    @db.Text(zero),
    @db.Null,
  ])
  assert_eq(stmt.query_rows_binary([input, Null])[0].values(), expected)
  stmt.close()
}
