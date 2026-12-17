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
  priv connect_timeout_ms : Int32
  priv ssl_mode : SslMode
  priv root_cert : String?
  priv require_channel_binding : Bool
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
/// Build an empty pool. Connections open lazily, with the same TLS and
/// timeout options as `Conn::connect`. Requiring channel binding also
/// requires VerifyFull; any connection failure is reported on acquisition.
pub fn Pool::new(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 5432,
  user~ : String,
  password~ : String,
  database~ : String,
  statement_timeout_ms~ : Int32 = 30_000,
  max_size~ : Int32 = 8,
  connect_timeout_ms~ : Int32 = 30_000,
  ssl_mode~ : SslMode = Prefer,
  root_cert? : String,
  require_channel_binding~ : Bool = false,
) -> Pool {
  {
    host,
    port,
    user,
    password,
    database,
    statement_timeout_ms,
    connect_timeout_ms,
    ssl_mode,
    root_cert,
    require_channel_binding,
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
  while self.idle.pop() is Some(conn) {
    if !conn.closed && !conn.busy && conn.status == b'I' {
      conn.borrower = Some(self)
      return conn
    }
    conn.close()
    self.live = self.live - 1
  }
  if self.live >= self.max_size {
    raise PoolError::Exhausted
  }
  // Reserve before the first suspension. Cancellation may bypass catch,
  // so the reservation itself needs unconditional cleanup until handed out.
  self.live = self.live + 1
  let mut borrowed = false
  defer (if !borrowed { self.live = self.live - 1 })
  let conn = Conn::connect(
    host=self.host,
    port=self.port,
    user=self.user,
    password=self.password,
    database=self.database,
    statement_timeout_ms=self.statement_timeout_ms,
    connect_timeout_ms=self.connect_timeout_ms,
    ssl_mode=self.ssl_mode,
    root_cert?=self.root_cert,
    require_channel_binding=self.require_channel_binding,
  ) catch {
    e => raise PoolError::Open(e)
  }
  if self.closed {
    conn.close()
    raise PoolError::Closed
  }
  conn.pooled = true
  conn.borrower = Some(self)
  borrowed = true
  conn
}

///|
/// Return one outstanding loan to its originating pool.
///
/// Only an idle (not in a transaction) connection is reused; one left in a
/// transaction or an error state is closed, which also rolls back its work.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  guard conn.borrower is Some(owner) && physical_equal(owner, self) else {
    return
  }
  conn.borrower = None
  let reusable = !self.closed &&
    !conn.closed &&
    !conn.busy &&
    conn.status == b'I'
  if reusable {
    self.idle.push(conn)
  } else {
    conn.close()
    self.live = self.live - 1
  }
}

///|
/// Run `body` with a connection, returning it afterwards and yielding its value.
///
/// A body that raises releases the connection on the way out; the connection is
/// not closed, because `release` decides that from its own state.
pub async fn[T] Pool::run(self : Pool, body : async (Conn) -> T) -> T {
  let conn = self.acquire()
  defer self.release(conn)
  body(conn)
}

///|
/// Close every idle connection and refuse further acquisition.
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
/// Slots occupied by pending opens, borrowed connections and idle connections.
pub fn Pool::live_count(self : Pool) -> Int32 {
  self.live
}

///|
/// The number of idle connections available without opening one.
pub fn Pool::idle_count(self : Pool) -> Int32 {
  self.idle.length()
}
