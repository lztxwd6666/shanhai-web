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
/// A `:memory:` database is private to one connection, so a pool over it must
/// hand out the same connection repeatedly. `max_size` is pinned to 1 in that
/// case rather than pretending several connections share the database.
pub fn Pool::new(path~ : String, max_size~ : Int32 = 4) -> Pool {
  let effective = if path == ":memory:" && max_size > 1 { 1 } else { max_size }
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
  match self.idle.pop() {
    Some(conn) =>
      if conn.closed {
        // A connection closed behind the pool's back frees its slot; try again.
        self.live = self.live - 1
        Pool::acquire(self)
      } else {
        conn
      }
    None => Pool::open_one(self)
  }
}

///|
/// Return a connection.
///
/// A closed connection is dropped rather than stored: storing it would hand a
/// dead handle to the next borrower. A connection returned after `close` is
/// closed too, so no live handle outlives the pool.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  if self.closed || conn.closed {
    if !conn.closed {
      conn.close()
    }
    self.live = if self.live > 0 { self.live - 1 } else { 0 }
    return
  }
  if self.idle.length() < self.max_size {
    self.idle.push(conn)
  } else {
    conn.close()
    self.live = self.live - 1
  }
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
/// A body that raises releases the connection on the way out; the connection is
/// not closed, because a SQLite statement failure leaves the connection usable.
pub fn[T] Pool::run(self : Pool, body : (Conn) -> T raise) -> T raise {
  let conn = self.acquire()
  // `errdefer` returns the connection on the error path without inspecting the
  // error, which is exactly the case the linter asks for.
  errdefer self.release(conn)
  let value = body(conn)
  self.release(conn)
  value
}

///|
/// Close every idle connection and refuse further acquisition. A connection
/// still lent out is closed by `release`.
pub fn Pool::close(self : Pool) -> Unit {
  self.closed = true
  for conn in self.idle {
    conn.close()
  }
  self.idle.clear()
  self.live = 0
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
