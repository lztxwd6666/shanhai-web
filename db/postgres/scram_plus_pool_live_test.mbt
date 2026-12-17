///|
async test "PostgreSQL pool opens multiple verified SCRAM-PLUS sessions" {
  guard @env.get_env_var("SHANHAI_PG_PLUS_CERT") is Some(cert) else { return }
  let pool = Pool::new(
    host="localhost",
    port=pg_port(),
    user="plus_fixture",
    password="synthetic-fixture",
    database="postgres",
    ssl_mode=VerifyFull,
    root_cert=cert,
    require_channel_binding=true,
    max_size=2,
  )
  defer pool.close()
  let first = pool.acquire()
  let second = pool.acquire()
  assert_true(!physical_equal(first, second))
  assert_eq(first.query("SELECT current_user"), [[Some("plus_fixture")]])
  assert_eq(second.query("SELECT current_user"), [[Some("plus_fixture")]])
  pool.release(first)
  pool.release(second)
  let reused = pool.acquire()
  defer pool.release(reused)
  assert_true(physical_equal(first, reused) || physical_equal(second, reused))
}

///|
async test "PostgreSQL pool returns typed error and releases reservation when PLUS is refused" {
  guard @env.get_env_var("SHANHAI_PG_PLUS_CERT") is Some(cert) else { return }
  let pool = Pool::new(
    host="localhost",
    port=pg_port(),
    user="trust_fixture",
    password="",
    database="postgres",
    ssl_mode=VerifyFull,
    root_cert=cert,
    require_channel_binding=true,
    max_size=1,
  )
  defer pool.close()
  for _ in 0..<2 {
    let rejected = try {
      let conn = pool.acquire()
      pool.release(conn)
      false
    } catch {
      PoolError::Open(PgError::Auth("scram_plus_required")) => true
      e => raise e
    }
    assert_true(rejected)
    assert_eq(pool.live_count(), 0)
  }
}
