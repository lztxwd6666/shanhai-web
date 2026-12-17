///|
/// A synchronous bounded connection pool. Reuse requires a successful
/// connector session reset and restoration of the configured database.
pub struct Pool {
  priv open_conn : () -> Conn raise MysqlError
  priv database : String
  priv max_size : Int32
  priv idle : Array[Int64]
  priv loans : Array[Conn]
  priv mut closed : Bool
}

///|
/// An acquisition failed before a connection was handed out.
#derive(Debug)
pub(all) suberror PoolError {
  Open(MysqlError)
  Exhausted
  Closed
}

///|
/// Create a pool that opens lazily. A nonpositive cap admits no loans.
pub fn Pool::new(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 3306,
  user~ : String,
  password~ : String,
  database~ : String,
  max_size~ : Int32 = 4,
) -> Pool {
  {
    open_conn: fn() -> Conn raise MysqlError {
      Conn::open(host~, port~, user~, password~, database~)
    },
    database,
    max_size,
    idle: [],
    loans: [],
    closed: false,
  }
}

///|
/// Borrow a session; each loan has a new connection wrapper.
pub fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  guard !self.closed else { raise PoolError::Closed }
  let conn = match self.idle.pop() {
    Some(handle) =>
      Conn::{ handle, closed: false, in_transaction_callback: false, }
    None => {
      guard self.loans.length() < self.max_size else {
        raise PoolError::Exhausted
      }
      (self.open_conn)() catch {
        e => raise PoolError::Open(e)
      }
    }
  }
  self.loans.push(conn)
  conn
}

///|
/// Return an outstanding loan. A returned wrapper is closed permanently.
/// If reset or restoration is unsupported or fails, retire the socket.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  for i, loan in self.loans {
    if physical_equal(loan, conn) {
      ignore(self.loans.remove(i))
      self.return_owned(conn)
      return
    }
  }
}

///|
fn Pool::return_owned(self : Pool, conn : Conn) -> Unit {
  guard !conn.closed && conn.handle != 0L else { return }
  if !self.closed && conn.reset_for_pool(self.database) {
    self.idle.push(conn.handle)
    conn.handle = 0L
    conn.closed = true
  } else {
    conn.close()
  }
}

///|
/// Borrow for a callback and release on either return or error.
pub fn[T] Pool::run(self : Pool, body : (Conn) -> T raise) -> T raise {
  let conn = self.acquire()
  defer self.release(conn)
  body(conn)
}

///|
/// Retire idle sockets and refuse future borrows. Outstanding loans
/// remain usable until returned, then close instead of being retained.
pub fn Pool::close(self : Pool) -> Unit {
  self.closed = true
  while self.idle.pop() is Some(handle) {
    sh_mysql_close(handle)
  }
}

///|
fn Conn::reset_for_pool(self : Conn, database : String) -> Bool {
  let bytes = @utf8.encode(database)
  sh_mysql_reset_session(self.handle, bytes, bytes.length()) == 0
}

///|
#borrow(database)
extern "C" fn sh_mysql_reset_session(
  conn : Int64,
  database : Bytes,
  length : Int32,
) -> Int32 = "sh_mysql_reset_session"
