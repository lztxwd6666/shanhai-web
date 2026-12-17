///|
async test "prepared PostgreSQL queries reuse one server statement on one connection" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  guard local_pg() is Some(other) else { fail("second fixture connection") }
  defer other.close()
  let sql = "SELECT $1::bigint AS amount"
  let query = conn.prepare_query(sql)
  for n in [7L, -12L] {
    let rows = query.query_rows([Int(n)])
    assert_eq(@db.row_int(rows[0], "amount"), Some(n))
  }
  let lookup = "SELECT count(*) FROM pg_prepared_statements WHERE statement = $1"
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("1")]])
  assert_eq(other.query_params(lookup, [Text(sql)]), [[Some("0")]])
  let wrong = try {
    ignore(query.query_rows([]))
    false
  } catch {
    PgError::Invalid("expected_params=1") => true
    e => raise e
  }
  assert_true(wrong)
  query.close()
  query.close()
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("0")]])
  let closed = try {
    ignore(query.query_rows([Int(1L)]))
    false
  } catch {
    PgError::Invalid("prepared_query_closed") => true
    e => raise e
  }
  assert_true(closed)
}

///|
async test "server invalidation of a prepared query is not silently replayed" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let query = conn.prepare_query("SELECT $1::text")
  ignore(conn.execute("DISCARD ALL"))
  let rejected = try {
    ignore(query.query_rows([Text("not replayed")]))
    false
  } catch {
    PgError::Server(code="26000", ..) => true
    e => raise e
  }
  assert_true(rejected)
  query.close()
  assert_eq(conn.query_params("SELECT $1::text", [Text("ready")]), [
    [Some("ready")],
  ])
}

///|
async test "pooled PostgreSQL connections reject prepared handles even after release" {
  let pool = Pool::new(
    host=pg_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port=pg_port(),
    user=pg_env("SHANHAI_PG_USER", "vben"),
    password=pg_env("SHANHAI_PG_PASSWORD", ""),
    database=pg_env("SHANHAI_PG_DATABASE", "vben_backend"),
    max_size=1,
  )
  defer pool.close()
  let conn = pool.acquire() catch {
    PoolError::Open(e) if optional_pg_error(e) => return
    e => raise e
  }
  for released in [false, true] {
    if released {
      pool.release(conn)
    }
    let rejected = try {
      ignore(conn.prepare_query("SELECT $1::text"))
      false
    } catch {
      PgError::Invalid("prepared_query_requires_standalone_connection") => true
      e => raise e
    }
    assert_true(rejected)
  }
  let next = pool.acquire()
  defer pool.release(next)
  assert_eq(next.query_params("SELECT $1::text", [Text("ready")]), [
    [Some("ready")],
  ])
}

///|
async test "prepared PostgreSQL queries can reuse binary results" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT $1::bigint AS amount, $2::bool AS enabled, decode('00ff', 'hex') AS payload, NULL::integer AS missing"
  let query = conn.prepare_query(sql)
  for n in [7L, -12L] {
    let rows = query.query_rows_binary([Int(n), Bool(true)])
    assert_eq(@db.row_int(rows[0], "amount"), Some(n))
    assert_eq(@db.row_int(rows[0], "enabled"), Some(1L))
    assert_eq(rows[0].values[2], @db.Blob(b"\x00\xff"))
    assert_eq(@db.row_int(rows[0], "missing"), None)
  }
  assert_eq(query.query_rows([Int(8L), Bool(false)]).length(), 1)
  let lookup = "SELECT count(*) FROM pg_prepared_statements WHERE statement = $1"
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("1")]])
  query.close()
  let unsupported = conn.prepare_query("SELECT $1::text")
  let rejected = try {
    ignore(unsupported.query_rows_binary([Text("normal")]))
    false
  } catch {
    PgError::Decode("unsupported_binary_type_oid=25") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(unsupported.query_rows([Text("ready")]).length(), 1)
  unsupported.close()
}
