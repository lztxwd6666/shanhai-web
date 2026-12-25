///|
/// A SQLite connection.
///
/// The handle crosses the C boundary as `Int64`: MoonBit's `Int` is 32-bit on
/// native and truncating a pointer destroys it.
pub struct Conn {
  mut handle : Int64
  mut closed : Bool
  priv mut borrower : Pool?
  priv mut savepoint_seq : UInt64
  priv mut in_transaction_callback : Bool
}

///|
/// Open a writable connection to `path`, creating the file when absent.
/// SQLite can otherwise succeed with a read-only fallback; reject it as Open.
///
/// `busy_ms` sets the busy timeout; concurrent writers get "database is locked"
/// without it, which is not an error a web request can retry cheaply.
/// Writable initialization requires foreign keys, NORMAL synchronization
/// and WAL for a persistent database. It closes the native handle and raises
/// Open if the required settings fail. Memory and temporary databases keep
/// their native non-WAL journal modes.
pub fn Conn::open(
  path~ : String,
  busy_ms~ : Int32 = 5000,
) -> Conn raise DbError {
  open_conn(path, busy_ms, 0)
}

///|
/// Open an existing main SQLite database read-only, with no creation or
/// write-mode initialization. This does not sandbox arbitrary SQL.
pub fn Conn::open_read_only(
  path~ : String,
  busy_ms~ : Int32 = 5000,
) -> Conn raise DbError {
  open_conn(path, busy_ms, 1)
}

///|
fn open_conn(
  path : String,
  busy_ms : Int32,
  read_only : Int32,
) -> Conn raise DbError {
  if !available() {
    raise DbError::Unavailable
  }
  let bytes = @utf8.encode(path)
  let handle = sh_db_open_mode(bytes, 0, bytes.length(), busy_ms, read_only)
  if handle == 0L {
    raise DbError::Open(last_error())
  }
  {
    handle,
    closed: false,
    borrower: None,
    savepoint_seq: 0,
    in_transaction_callback: false,
  }
}

///|
/// Open an in-memory database. Useful for tests and caches.
pub fn Conn::memory() -> Conn raise DbError {
  Conn::open(path=":memory:")
}

///|
/// Close this connection to further work, including work through already
/// prepared statements. Finalize those statements to release their resources.
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed && self.handle != 0L {
    self.closed = true
    sh_db_close(self.handle)
    self.handle = 0L
  }
}

///|
/// Execute one or more statements without parameters.
/// An embedded NUL byte raises Step before any statement runs.
///
/// Intended for migrations (`CREATE TABLE ...`, `PRAGMA ...`); use `prepare`
/// for anything a request supplies.
pub fn Conn::exec(self : Conn, sql : String) -> Unit raise DbError {
  self.ensure_can_execute()
  let bytes = @utf8.encode(sql)
  if sh_db_exec(self.handle, bytes, 0, bytes.length()) != 0 {
    raise DbError::Step(last_error())
  }
}

///|
/// Prepare the first SQLite statement in the input. The statement owns its
/// SQL text after this call. Empty, comment-only or embedded-NUL input
/// raises Prepare; use exec to run scripts.
pub fn Conn::prepare(self : Conn, sql : String) -> Statement raise DbError {
  self.prepare_sql(sql, check_tail=false)
}

///|
/// Prepare one statement from trusted developer SQL. An uncompiled tail may
/// contain whitespace, semicolons or comments, but not another statement.
/// Like prepare, an embedded NUL is rejected before compilation.
/// SQLite can apply effects while compiling the first statement, even when
/// this check later rejects its tail. This is not a security boundary.
pub fn Conn::prepare_one(self : Conn, sql : String) -> Statement raise DbError {
  self.prepare_sql(sql, check_tail=true)
}

///|
fn Conn::prepare_sql(
  self : Conn,
  sql : String,
  check_tail~ : Bool,
) -> Statement raise DbError {
  self.ensure_can_execute()
  let bytes = @utf8.encode(sql)
  let handle = if check_tail {
    sh_db_prepare_one(self.handle, bytes, 0, bytes.length())
  } else {
    sh_db_prepare(self.handle, bytes, 0, bytes.length())
  }
  if handle == 0L {
    raise DbError::Prepare(last_error())
  }
  { handle, done: false, owner: self, completed: false, }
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
/// Reject new work after SQLite has rolled back a live callback's scope.
/// Reset and finalize may still clean up existing statements.
fn Conn::ensure_can_execute(self : Conn) -> Unit raise DbError {
  self.ensure_open()
  guard !self.in_transaction_callback || sh_db_autocommit(self.handle) == 0 else {
    raise DbError::Step("transaction ended inside its callback")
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
/// Run `body` in a transaction. The outer call uses BEGIN IMMEDIATE. Under
/// an existing transaction (including a manual BEGIN), release a savepoint
/// on success or roll back to it on error and propagate the original error.
/// Leave transaction control to this helper inside the callback. SQLite can
/// roll back the entire transaction on some errors. If the callback catches
/// one, further execution in that callback raises Step until it unwinds.
pub fn[T] Conn::transaction(self : Conn, body : (Conn) -> T raise) -> T raise {
  self.transaction_decide(conn => Commit(body(conn)))
}

///|
/// Preserve the outer callback's guard when a nested callback unwinds.
fn[T] Conn::run_transaction_body(
  self : Conn,
  body : (Conn) -> T raise,
) -> T raise {
  let previous = self.in_transaction_callback
  self.in_transaction_callback = true
  defer {
    self.in_transaction_callback = previous
  }
  let value = body(self)
  self.ensure_can_execute()
  value
}

///|
/// ROLLBACK TO keeps the savepoint open. Release it only after the rollback
/// succeeds. SQLite can already have rolled back the entire transaction
/// (for example, on an OR ROLLBACK conflict); preserve the original error.
fn rollback_savepoint(conn : Conn, name : String) -> Unit {
  if conn.closed || sh_db_autocommit(conn.handle) != 0 {
    return
  }
  conn.exec("ROLLBACK TO SAVEPOINT " + name + "; RELEASE SAVEPOINT " + name) catch {
    // A lost savepoint must not let an outer COMMIT keep a failed block.
    _ => {
      rollback(conn)
      if sh_db_autocommit(conn.handle) == 0 {
        conn.close()
      }
    }
  }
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
extern "C" fn sh_db_open_mode(
  path : Bytes,
  offset : Int32,
  len : Int32,
  busy_ms : Int32,
  read_only : Int32,
) -> Int64 = "sh_db_open_mode"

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

///|
#borrow(sql)
extern "C" fn sh_db_prepare_one(
  conn : Int64,
  sql : Bytes,
  offset : Int32,
  len : Int32,
) -> Int64 = "sh_db_prepare_one"
