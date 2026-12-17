///|
priv suberror ScopeFixtureError {
  Stop
}

///|
async test "prepared scope deallocates on return and callback error" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT $1::bigint AS amount"
  let lookup = "SELECT count(*) FROM pg_prepared_statements WHERE statement = $1"
  let escaped = conn.with_prepared_query(sql, async fn(query) {
    for amount in [10L, 20L] {
      let rows = query.query_rows([Int(amount)])
      assert_eq(@db.row_int(rows[0], "amount"), Some(amount))
    }
    assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("1")]])
    query
  })
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("0")]])
  let closed = try {
    ignore(escaped.query_rows([Int(30L)]))
    false
  } catch {
    PgError::Invalid("prepared_query_closed") => true
    e => raise e
  }
  assert_true(closed)
  let rejected = try {
    conn.with_prepared_query(sql, async fn(query) {
      ignore(query.query_rows([Int(30L)]))
      raise ScopeFixtureError::Stop
    })
    false
  } catch {
    ScopeFixtureError::Stop => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("0")]])
}
