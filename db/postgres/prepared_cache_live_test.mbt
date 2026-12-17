///|
async test "explicit prepared cache reuses and evicts named statements" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let cache = conn.prepared_cache(1)
  let first = "SELECT $1::bigint AS amount"
  let second = "SELECT $1::bigint AS another"
  let lookup = "SELECT name FROM pg_prepared_statements WHERE statement = $1"
  ignore(cache.query_rows(first, [Int(10L)]))
  let names = conn.query_params(lookup, [Text(first)])
  assert_eq(names.length(), 1)
  let rows = cache.query_rows(first, [Int(20L)])
  assert_eq(@db.row_int(rows[0], "amount"), Some(20L))
  assert_eq(conn.query_params(lookup, [Text(first)]), names)
  ignore(cache.query_rows(second, [Int(30L)]))
  assert_eq(conn.query_params(lookup, [Text(first)]), [])
  assert_eq(conn.query_params(lookup, [Text(second)]).length(), 1)
  cache.close()
  cache.close()
  assert_eq(conn.query_params(lookup, [Text(second)]), [])
}

///|
async test "explicit prepared cache evicts a discarded statement without retrying" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let cache = conn.prepared_cache(2)
  let sql = "SELECT $1::bigint AS amount"
  ignore(cache.query_rows(sql, [Int(1L)]))
  ignore(conn.execute("DISCARD ALL"))
  let invalid = try {
    ignore(cache.query_rows(sql, [Int(2L)]))
    false
  } catch {
    PgError::Server(code="26000", ..) => true
    e => raise e
  }
  assert_true(invalid)
  let rows = cache.query_rows(sql, [Int(3L)])
  assert_eq(@db.row_int(rows[0], "amount"), Some(3L))
  cache.close()
}
