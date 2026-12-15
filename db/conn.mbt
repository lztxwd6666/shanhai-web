///|
/// A SQLite connection.
///
/// The handle crosses the C boundary as `Int64`: MoonBit's `Int` is 32-bit on
/// native and truncating a pointer destroys it.
pub struct Conn {
  mut handle : Int64
  mut closed : Bool
  priv mut borrower : Pool?
}

///|
/// Open a connection to `path`, creating the file when absent.
///
/// `busy_ms` sets the busy timeout; concurrent writers get "database is locked"
/// without it, which is not an error a web request can retry cheaply.
pub fn Conn::open(
  path~ : String,
  busy_ms~ : Int32 = 5000,
) -> Conn raise DbError {
  if !available() {
    raise DbError::Unavailable
  }
  let bytes = @utf8.encode(path)
  let handle = sh_db_open(bytes, 0, bytes.length(), busy_ms)
  if handle == 0L {
    raise DbError::Open(last_error())
  }
  { handle, closed: false, borrower: None, }
}

///|
/// Open an in-memory database. Useful for tests and caches.
pub fn Conn::memory() -> Conn raise DbError {
  Conn::open(path=":memory:")
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed && self.handle != 0L {
    self.closed = true
    sh_db_close(self.handle)
    self.handle = 0L
  }
}

///|
/// Execute one or more statements without parameters.
///
/// Intended for migrations (`CREATE TABLE ...`, `PRAGMA ...`); use `prepare`
/// for anything a request supplies.
pub fn Conn::exec(self : Conn, sql : String) -> Unit raise DbError {
  Conn::ensure_open(self)
  let bytes = @utf8.encode(sql)
  if sh_db_exec(self.handle, bytes, 0, bytes.length()) != 0 {
    raise DbError::Step(last_error())
  }
}

///|
/// Prepare a statement. The statement owns its SQL text after this call.
pub fn Conn::prepare(self : Conn, sql : String) -> Statement raise DbError {
  Conn::ensure_open(self)
  let bytes = @utf8.encode(sql)
  let handle = sh_db_prepare(self.handle, bytes, 0, bytes.length())
  if handle == 0L {
    raise DbError::Prepare(last_error())
  }
  { handle, done: false, }
}

///|
/// Reject work on a closed connection instead of passing a zero handle into
/// SQLite and reporting a stale driver message.
fn Conn::ensure_open(self : Conn) -> Unit raise DbError {
  if self.closed || self.handle == 0L {
    raise DbError::Open("connection is closed")
  }
}

///|
/// Rows changed by the most recent statement.
pub fn Conn::changes(self : Conn) -> Int64 {
  sh_db_changes(self.handle)
}

///|
/// The rowid of the most recent successful insert.
pub fn Conn::last_insert_rowid(self : Conn) -> Int64 {
  sh_db_last_insert_rowid(self.handle)
}

///|
/// Run `body` inside a transaction, committing on return and rolling back on
/// error.
///
/// The block receives the connection; nesting is not attempted because SQLite
/// has no nested transactions without savepoints.
pub fn[T] Conn::transaction(self : Conn, body : (Conn) -> T raise) -> T raise {
  self.exec("BEGIN IMMEDIATE")
  // `errdefer` is the idiomatic rollback: it runs only when the block raises,
  // and leaves the error untouched.
  errdefer rollback(self)
  let value = body(self)
  self.exec("COMMIT")
  value
}

///|
/// Swallow rollback failures: the transaction is already being abandoned, and a
/// secondary error would mask the one that caused the rollback.
fn rollback(conn : Conn) -> Unit {
  conn.exec("ROLLBACK") catch {
    _ => ()
  }
}

///|
#borrow(path)
extern "C" fn sh_db_open(
  path : Bytes,
  offset : Int32,
  len : Int32,
  busy_ms : Int32,
) -> Int64 = "sh_db_open"

///|
extern "C" fn sh_db_autocommit(conn : Int64) -> Int32 = "sh_db_autocommit"

///|
extern "C" fn sh_db_close(conn : Int64) = "sh_db_close"

///|
#borrow(sql)
extern "C" fn sh_db_exec(
  conn : Int64,
  sql : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 = "sh_db_exec"

///|
extern "C" fn sh_db_changes(conn : Int64) -> Int64 = "sh_db_changes"

///|
extern "C" fn sh_db_last_insert_rowid(conn : Int64) -> Int64 = "sh_db_last_insert_rowid"

///|
#borrow(sql)
extern "C" fn sh_db_prepare(
  conn : Int64,
  sql : Bytes,
  offset : Int32,
  len : Int32,
) -> Int64 = "sh_db_prepare"
