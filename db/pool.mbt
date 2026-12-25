///|
/// A bounded pool of connections.
///
/// SQLite is a file, and a file needs one writer; the pool exists to keep the
/// API uniform with a networked driver and to serialize access from the
/// single-threaded runtime. It never hands out more than `max_size` live
/// connections and fails fast with `Exhausted` when they are all borrowed,
/// because blocking for a connection would stall the whole event loop.
pub struct Pool {
  /// The database path, re-opened when the pool needs another connection.
  path : String
  max_size : Int32
  idle : Array[Conn]
  /// Connections handed out plus connections idle. The count is explicit
  /// because an idle connection also occupies a slot; deriving it from
  /// `idle.length()` cannot see a borrower holding a connection.
  mut live : Int32
  mut closed : Bool
}

///|
/// Pool errors.
#derive(Debug)
pub(all) suberror PoolError {
  /// The pool could not open a connection.
  Open(String)
  /// Every connection is in use.
  Exhausted
  /// The pool was closed.
  Closed
}

///|
/// Build an empty pool; connections open lazily.
///
/// A `:memory:` or empty-path temporary database is private to one native
/// connection. Such a pool caps `max_size` at 1 and reuses that native
/// session across loans.
pub fn Pool::new(path~ : String, max_size~ : Int32 = 4) -> Pool {
  let private_database = path == ":memory:" || path.is_empty()
  let effective = if private_database && max_size > 1 { 1 } else { max_size }
  { path, max_size: effective, idle: [], live: 0, closed: false, }
}

///|
/// Take a connection, opening one when the pool has room.
///
/// It is an error to acquire after `close`, and a closed connection is never
/// returned to a caller.
pub fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  if self.closed {
    raise PoolError::Closed
  }
  while self.idle.pop() is Some(conn) {
    if !conn.closed {
      conn.borrower = Some(self)
      return conn
    }
    self.live = self.live - 1
  }
  let conn = self.open_one()
  conn.borrower = Some(self)
  conn
}

///|
/// Return one outstanding loan to its own pool. The returned `Conn` is
/// closed to further work even if the native connection is reused. Finalize
/// statements before returning the loan. Unfinished transactions are rolled
/// back to preserve an in-memory database; retire the connection if cleanup fails.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  guard conn.borrower is Some(owner) && physical_equal(owner, self) else {
    return
  }
  conn.borrower = None
  if !self.closed && !conn.closed {
    if sh_db_autocommit(conn.handle) == 0 {
      rollback(conn)
    }
    if sh_db_autocommit(conn.handle) != 0 {
      // Move the native session, not the borrower object, into the idle list.
      // A delayed release or close from this loan cannot affect its successor.
      let idle : Conn = { ..conn, in_transaction_callback: false, }
      conn.handle = 0L
      conn.closed = true
      self.idle.push(idle)
      return
    }
  }
  conn.close()
  self.live = self.live - 1
}

///|
/// Open one more connection, up to the cap.
fn Pool::open_one(self : Pool) -> Conn raise PoolError {
  if self.live >= self.max_size {
    raise PoolError::Exhausted
  }
  let conn = Conn::open(path=self.path) catch {
    DbError::Unavailable => raise PoolError::Open("sqlite unavailable")
    DbError::Open(m) => raise PoolError::Open(m)
    _ => raise PoolError::Open("cannot open database")
  }
  self.live = self.live + 1
  conn
}

///|
/// Run `body` with a connection, returning it afterwards and yielding its value.
///
/// A body that raises also returns its loan. Only the native session can be
/// reused: do not retain the `Conn` or a statement for work after the callback.
pub fn[T] Pool::run(self : Pool, body : (Conn) -> T raise) -> T raise {
  let conn = self.acquire()
  defer self.release(conn)
  body(conn)
}

///|
/// Close every idle connection and refuse further acquisition. A connection
/// still lent out is closed by `release`.
pub fn Pool::close(self : Pool) -> Unit {
  self.closed = true
  for conn in self.idle {
    conn.close()
  }
  self.live = self.live - self.idle.length()
  self.idle.clear()
}

///|
/// Whether the pool has been closed.
pub fn Pool::is_closed(self : Pool) -> Bool {
  self.closed
}

///|
/// The number of connections currently open, borrowed or idle.
pub fn Pool::live_count(self : Pool) -> Int32 {
  self.live
}

///|
/// The number of idle connections available without opening one.
pub fn Pool::idle_count(self : Pool) -> Int32 {
  self.idle.length()
}
