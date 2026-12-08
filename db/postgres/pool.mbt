///|
/// A bounded pool of PostgreSQL connections.
///
/// A connection is a protocol stream with per-connection state (transaction
/// status, prepared statements), so concurrent borrowers need separate
/// connections. The pool opens lazily, never holds more than `max_size` live
/// connections, and fails fast with `Exhausted` rather than blocking the
/// single-threaded event loop.
pub struct Pool {
  host : String
  port : UInt16
  user : String
  password : String
  database : String
  statement_timeout_ms : Int32
  max_size : Int32
  idle : Array[Conn]
  mut live : Int32
  mut closed : Bool
}

///|
/// Pool errors.
#derive(Debug)
pub(all) suberror PoolError {
  /// A connection could not be opened.
  Open(PgError)
  /// Every connection is in use.
  Exhausted
  /// The pool was closed.
  Closed
}

///|
/// Build an empty pool; connections open lazily.
pub fn Pool::new(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 5432,
  user~ : String,
  password~ : String,
  database~ : String,
  statement_timeout_ms~ : Int32 = 30_000,
  max_size~ : Int32 = 8,
) -> Pool {
  {
    host,
    port,
    user,
    password,
    database,
    statement_timeout_ms,
    max_size,
    idle: [],
    live: 0,
    closed: false,
  }
}

///|
/// Take a connection, opening one when the pool has room.
pub async fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  if self.closed {
    raise PoolError::Closed
  }
  match self.idle.pop() {
    Some(conn) =>
      if conn.closed || conn.status != b'I' {
        // A borrowed connection that was returned mid-transaction or closed
        // cannot be trusted; free its slot and take another.
        conn.close()
        self.live = self.live - 1
        Pool::acquire(self)
      } else {
        conn
      }
    None =>
      if self.live >= self.max_size {
        raise PoolError::Exhausted
      } else {
        let conn = Conn::connect(
          host=self.host,
          port=self.port,
          user=self.user,
          password=self.password,
          database=self.database,
          statement_timeout_ms=self.statement_timeout_ms,
        ) catch {
          e => raise PoolError::Open(e)
        }
        self.live = self.live + 1
        conn
      }
  }
}

///|
/// Return a connection.
///
/// Only an idle (not in a transaction) connection is reused; one left in a
/// transaction or an error state is closed, which also rolls back its work.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  let reusable = !self.closed && !conn.closed && conn.status == b'I'
  if reusable && self.idle.length() < self.max_size {
    self.idle.push(conn)
  } else {
    conn.close()
    self.live = if self.live > 0 { self.live - 1 } else { 0 }
  }
}

///|
/// Run `body` with a connection, returning it afterwards and yielding its value.
pub async fn[T] Pool::run(self : Pool, body : async (Conn) -> T) -> T {
  let conn = self.acquire() catch {
    PoolError::Open(e) => raise PoolError::Open(e)
    PoolError::Exhausted => raise PoolError::Exhausted
    PoolError::Closed => raise PoolError::Closed
  }
  let outcome : Result[T, Error] = Ok(body(conn)) catch { e => Err(e) }
  match outcome {
    Ok(value) => {
      self.release(conn)
      value
    }
    Err(e) => {
      self.release(conn)
      raise e
    }
  }
}

///|
/// Close every idle connection and refuse further acquisition.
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
