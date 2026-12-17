///|
async test "invalidate only one cached PostgreSQL statement after a projection change" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let cache = conn.prepared_cache(2)
  ignore(
    conn.execute("CREATE TEMP TABLE cache_projection (id INTEGER PRIMARY KEY)"),
  )
  ignore(
    conn.execute_params("INSERT INTO cache_projection VALUES ($1)", [Int(1L)]),
  )
  let sql = "SELECT * FROM cache_projection WHERE id = $1"
  let other = "SELECT $1::bigint AS amount"
  let lookup = "SELECT name FROM pg_prepared_statements WHERE statement = $1"
  let first = cache.query_rows(sql, [Int(1L)])
  assert_eq(first[0].names(), ["id"])
  ignore(cache.query_rows(other, [Int(7L)]))
  let original = conn.query_params(lookup, [Text(sql)])
  let preserved = conn.query_params(lookup, [Text(other)])
  assert_eq(original.length(), 1)
  assert_eq(preserved.length(), 1)
  ignore(conn.execute("ALTER TABLE cache_projection ADD COLUMN note TEXT"))
  assert_true(cache.invalidate(sql))
  assert_false(cache.invalidate(sql))
  assert_eq(conn.query_params(lookup, [Text(sql)]), [])
  assert_eq(conn.query_params(lookup, [Text(other)]), preserved)
  let second = cache.query_rows(sql, [Int(1L)])
  assert_eq(second[0].names(), ["id", "note"])
  let updated = conn.query_params(lookup, [Text(sql)])
  assert_eq(updated.length(), 1)
  assert_true(updated != original)
  cache.close()
}
