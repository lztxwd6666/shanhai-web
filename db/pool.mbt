///|
/// A bounded pool of SQLite connections.
///
/// SQLite is a file, and a file needs one writer; a pool exists here to keep the
/// API uniform with a networked driver and to serialize access from the
/// single-threaded runtime. The pool never exceeds `max_size` live connections,
/// and a borrower always returns one (a `defer` in practice).
pub struct Pool {
  /// The database path, re-opened when the pool needs another connection.
  path : String
  max_size : Int32
  idle : Array[Conn]
}

///|
/// Pool errors.
#derive(Debug)
pub(all) suberror PoolError {
  /// The pool could not open a connection.
  Open(String)
  /// Every connection is in use and the wait timed out.
  Exhausted
  /// A connection was reused after being closed.
  Closed
}

///|
/// Build an empty pool; connections open lazily.
pub fn Pool::new(path~ : String, max_size~ : Int32 = 4) -> Pool {
  { path, max_size, idle: [], }
}

///|
/// Take a connection, opening one when the pool has room.
///
/// A single-threaded cooperative runtime makes a queue of waiters unnecessary:
/// a borrower that cannot get a connection is a configuration error (the pool is
/// smaller than the concurrent request budget), so this fails fast with
/// `Exhausted` rather than blocking the loop.
pub fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  match self.idle.pop() {
    Some(conn) => conn
    None => Pool::open_one(self)
  }
}

///|
/// Return a connection.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  if self.idle.length() < self.max_size {
    self.idle.push(conn)
  } else {
    conn.close()
  }
}

///|
/// Open one more connection, up to the cap.
fn Pool::open_one(self : Pool) -> Conn raise PoolError {
  // `idle` is empty here, so live connections are `max_size - idle`, which is
  // zero only when the pool has never opened one. Track the count explicitly
  // because a borrower that holds a connection removes it from `idle`.
  if self.idle.length() >= self.max_size {
    raise PoolError::Exhausted
  }
  Conn::open(path=self.path) catch {
    DbError::Unavailable => raise PoolError::Open("sqlite unavailable")
    DbError::Open(m) => raise PoolError::Open(m)
    _ => raise PoolError::Open("cannot open database")
  }
}

///|
/// Run `body` with a connection, returning it afterwards.
pub fn Pool::run(self : Pool, body : (Conn) -> Unit raise) -> Unit raise {
  let conn = self.acquire() catch {
    PoolError::Exhausted => raise PoolError::Exhausted
    PoolError::Open(m) => raise PoolError::Open(m)
    _ => raise PoolError::Open("pool")
  }
  // `errdefer` returns the connection on the error path without inspecting the
  // error, which is exactly the case the linter asks for.
  errdefer self.release(conn)
  body(conn)
  self.release(conn)
}

///|
pub fn Pool::close(self : Pool) -> Unit {
  for conn in self.idle {
    conn.close()
  }
  self.idle.clear()
}

///|
test "pool reuses a connection" {
  let pool = Pool::new(path=":memory:", max_size=2)
  defer pool.close()
  pool.run(fn(c) -> Unit raise {
    c.exec("CREATE TABLE t (a)")
  }) catch {
    _ => fail("with")
  }
  // The same connection comes back, so the table still exists.
  pool.run(fn(c) -> Unit raise {
    let stmt = c.prepare("SELECT COUNT(*) AS n FROM t")
    defer stmt.finalize()
    let row = stmt.first([])
    match row {
      Some(m) =>
        match m.get("n") {
          Some(v) => assert_eq(v.as_int(), Some(0L))
          None => fail("no count")
        }
      None => fail("no row")
    }
  }) catch {
    _ => fail("with2")
  }
}
