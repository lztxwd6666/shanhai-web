///|
/// Lifecycle regression tests.

///|
test "a closed connection reports a clear error" {
  let conn = Conn::memory() catch { _ => fail("open") }
  conn.close()
  let message = try {
    conn.exec("SELECT 1")
    "no error"
  } catch {
    DbError::Open(m) => m
    e => "wrong error: \{e}"
  }
  assert_eq(message, "connection is closed")
}

///|
test "the SQLite pool only accepts its own outstanding loan once" {
  let pool = Pool::new(path=":memory:")
  let other = Pool::new(path=":memory:")
  defer pool.close()
  defer other.close()
  let conn = pool.acquire()
  conn.exec("CREATE TABLE notes (id INTEGER)")
  other.release(conn)
  assert_eq(other.idle_count(), 0)
  pool.release(conn)
  pool.release(conn)
  assert_eq(pool.idle_count(), 1)
  assert_eq(pool.live_count(), 1)
  let again = pool.acquire()
  assert_true(physical_equal(conn, again))
  again.exec("INSERT INTO notes VALUES (1)")
  pool.close()
  pool.close()
  assert_eq(pool.live_count(), 1)
  pool.release(again)
  pool.release(again)
  assert_true(again.closed)
  assert_eq(pool.live_count(), 0)
  assert_eq(pool.idle_count(), 0)
}

///|
test "SQLite releases roll back unfinished work without losing the memory database" {
  let pool = Pool::new(path=":memory:")
  defer pool.close()
  let first = pool.acquire()
  first.exec("CREATE TABLE notes (id INTEGER); INSERT INTO notes VALUES (1)")
  first.exec("BEGIN; INSERT INTO notes VALUES (2)")
  pool.release(first)
  let raised = try {
    pool.run(fn(c) -> Unit raise {
      c.exec("BEGIN; INSERT INTO notes VALUES (3)")
      raise Failure("cancelled")
    })
    false
  } catch {
    Failure("cancelled") => true
    _ => false
  }
  assert_true(raised)
  let ids = pool.run(fn(c) -> Array[Value?] raise {
    let stmt = c.prepare("SELECT id FROM notes ORDER BY id")
    defer stmt.finalize()
    stmt.all([]).map(row => row.at(0))
  })
  assert_eq(ids, [Some(Integer(1L))])
  assert_eq(pool.live_count(), 1)
  assert_eq(pool.idle_count(), 1)
}
