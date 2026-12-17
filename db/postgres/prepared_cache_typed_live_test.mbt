///|
async test "typed decoder rejection keeps a cached PostgreSQL statement live" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let cache = conn.prepared_cache(1)
  let sql = "SELECT $1::text AS reading WHERE $2::bool"
  let lookup = "SELECT name FROM pg_prepared_statements WHERE statement = $1"
  let first : Array[ReportReading] = cache.query_typed(sql, [
    Text("20"),
    Bool(true),
  ])
  assert_eq(first.map(row => row.reading), [20L])
  let names = conn.query_params(lookup, [Text(sql)])
  assert_eq(names.length(), 1)
  let rejected = try {
    let _ : Array[ReportReading] = cache.query_typed(sql, [
      Text("pending"),
      Bool(true),
    ])
    false
  } catch {
    PgError::Decode("row 1 did not decode") => true
    e => raise e
  }
  assert_true(rejected)
  let empty : Array[ReportReading] = cache.query_typed(sql, [
    Text("pending"),
    Bool(false),
  ])
  assert_eq(empty.length(), 0)
  let next : Array[ReportReading] = cache.query_typed(sql, [
    Text("21"),
    Bool(true),
  ])
  assert_eq(next.map(row => row.reading), [21L])
  assert_eq(conn.query_params(lookup, [Text(sql)]), names)
  cache.close()
}
