///|
async test "pool transaction_result rolls back returned business failures" {
  guard local_pg() is Some(probe) else { return }
  probe.close()
  let pool = Pool::new(
    host=pg_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port=pg_port(),
    user=pg_env("SHANHAI_PG_USER", "vben"),
    password=pg_env("SHANHAI_PG_PASSWORD", ""),
    database=pg_env("SHANHAI_PG_DATABASE", "vben_backend"),
    max_size=1,
  )
  defer pool.close()
  pool.run(async fn(c) {
    ignore(c.execute("CREATE TEMP TABLE uow (id INTEGER PRIMARY KEY)"))
  })
  let saved : Result[Int32, String] = pool.transaction_result(async fn(c) {
    ignore(c.execute_params("INSERT INTO uow VALUES ($1)", [Int(1L)]))
    Ok(42)
  })
  assert_eq(saved, Ok(42))
  let declined : Result[Int32, String] = pool.transaction_result(async fn(c) {
    ignore(c.execute_params("INSERT INTO uow VALUES ($1)", [Int(2L)]))
    Err("application declined")
  })
  assert_eq(declined, Err("application declined"))
  let rejected = try {
    let result : Result[Int32, String] = pool.transaction_result(async fn(c) {
      ignore(c.execute_params("INSERT INTO uow VALUES ($1)", [Int(3L)]))
      ignore(c.execute_params("INSERT INTO uow VALUES ($1)", [Int(1L)]))
      Ok(0)
    })
    ignore(result)
    false
  } catch {
    PgError::Server(code="23505", ..) => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(pool.idle_count(), 1)
  assert_eq(
    pool.run(async fn(c) { c.query("SELECT id FROM uow ORDER BY id") }),
    [[Some("1")]],
  )
}

///|
async test "pool transaction_result does not report a business rejection before confirmed rollback" {
  guard local_pg() is Some(probe) else { return }
  probe.close()
  let pool = Pool::new(
    host=pg_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port=pg_port(),
    user=pg_env("SHANHAI_PG_USER", "vben"),
    password=pg_env("SHANHAI_PG_PASSWORD", ""),
    database=pg_env("SHANHAI_PG_DATABASE", "vben_backend"),
    max_size=1,
  )
  defer pool.close()
  let unconfirmed = try {
    let result : Result[Int32, String] = pool.transaction_result(async fn(
      conn,
    ) {
      assert_eq(conn.query("SELECT 1"), [[Some("1")]])
      conn.close()
      Err("application declined")
    })
    ignore(result)
    false
  } catch {
    PgError::Io("transaction_rollback_unconfirmed") => true
    e => raise e
  }
  assert_true(unconfirmed)
  assert_eq(pool.live_count(), 0)
  assert_eq(pool.run(async fn(conn) { conn.query("SELECT 2") }), [[Some("2")]])
}
