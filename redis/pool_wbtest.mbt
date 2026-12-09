///|
/// A closed connection handed back to the pool must not be stored for the next
/// borrower: the next `acquire` would return a dead handle. The SQLite and
/// PostgreSQL pools already drop it; the Redis pool must too.
async test "release drops a closed connection instead of pooling it" {
  let pool = Pool::new(max_size=1)
  defer pool.close()
  let conn = pool.acquire() catch { _ => return }
  conn.close()
  pool.release(conn)
  assert_eq(pool.idle.length(), 0)
  assert_eq(pool.live, 0)
}

///|
/// A connection that closed while sitting idle (server restart, timeout) must
/// be skipped on `acquire` rather than handed out. The side table simulates an
/// idle entry that died behind the pool's back.
async test "acquire skips a connection that died while idle" {
  let pool = Pool::new(max_size=2)
  defer pool.close()
  let conn = pool.acquire() catch { _ => return }
  conn.close()
  // Put the dead connection into idle directly; `release` now refuses it, so
  // this is the only way to model a connection that closed after being pooled.
  pool.idle.push(conn)
  pool.live = 1
  let next = pool.acquire() catch { _ => fail("acquire after dead idle") }
  // The dead one was dropped and a fresh connection took its place.
  assert_eq(pool.idle.length(), 0)
  assert_false(next.closed)
  pool.release(next)
}
