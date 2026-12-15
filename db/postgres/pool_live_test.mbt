///|
/// Pool integration tests against a real PostgreSQL server.

///|
async test "pool reuses, caps, returns values, and closes" {
  let host = pg_env("SHANHAI_PG_HOST", "127.0.0.1")
  let user = pg_env("SHANHAI_PG_USER", "vben")
  let password = pg_env("SHANHAI_PG_PASSWORD", "")
  let database = pg_env("SHANHAI_PG_DATABASE", "vben_backend")
  let pool = Pool::new(
    host~,
    port=pg_port(),
    user~,
    password~,
    database~,
    max_size=1,
  )
  defer pool.close()
  let first = pool.acquire() catch {
    PoolError::Open(e) if optional_pg_error(e) => return
    e => raise e
  }
  assert_eq(pool.live_count(), 1)
  // The one slot is borrowed: a second acquisition fails fast.
  let exhausted = try {
    let extra = pool.acquire()
    extra.close()
    false
  } catch {
    PoolError::Exhausted => true
    _ => false
  }
  assert_true(exhausted)
  // A released idle connection is reused, not reopened.
  pool.release(first)
  assert_eq(pool.idle_count(), 1)
  let value = pool.run(async fn(c) {
    let rows = c.query("SELECT 41 + 1") catch { _ => fail("query") }
    rows[0][0]
  }) catch {
    _ => fail("run")
  }
  assert_eq(value, Some("42"))
  assert_eq(pool.idle_count(), 1)
  pool.close()
  assert_true(pool.is_closed())
  let closed = try {
    let c = pool.acquire()
    c.close()
    false
  } catch {
    PoolError::Closed => true
    _ => false
  }
  assert_true(closed)
}
