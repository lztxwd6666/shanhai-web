///|
/// A Redis connection over the async socket.
///
/// One request in flight at a time: a caller sends a command and reads one reply
/// before sending the next. Pipelining is a pool concern (several connections),
/// which is the simpler correct design for a single-threaded runtime.
pub struct Conn {
  socket : @socket.Tcp
  mut buffer : @buffer.Buffer
  /// Offset of the first unconsumed byte.
  mut pos : Int32
  mut closed : Bool
  priv timeout_ms : Int32
  priv max_reply_bytes : Int32
  priv mut busy : Bool
  priv mut borrower : Pool?
}

///|
const DEFAULT_TIMEOUT_MS : Int32 = 30_000

///|
/// A wire-byte budget for one reply, including all framing and nested items.
const DEFAULT_MAX_REPLY_BYTES : Int32 = 67_108_864

///|
/// Redis errors.
#derive(Debug)
pub(all) suberror RedisError {
  /// The connection could not be established.
  Connect(String)
  /// The transport failed.
  Io(String)
  /// The server rejected the command.
  Server(String)
  /// The reply was not valid RESP.
  Protocol(String)
}

///|
/// Connect to host:port, optionally authenticating and selecting a database.
/// One positive deadline covers connection establishment and the entire
/// handshake. Subsequent commands each receive a fresh deadline of this size.
/// Each reply has a separate 64 MiB wire-byte budget by default.
pub async fn Conn::connect(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 6379,
  password? : String,
  db? : Int32,
  timeout_ms~ : Int32 = DEFAULT_TIMEOUT_MS,
  max_reply_bytes~ : Int32 = DEFAULT_MAX_REPLY_BYTES,
) -> Conn raise RedisError {
  if timeout_ms <= 0 {
    raise RedisError::Connect("timeout_ms must be positive")
  }
  if max_reply_bytes <= 0 {
    raise RedisError::Connect("max_reply_bytes must be positive")
  }
  @async.with_timeout(
    timeout_ms,
    async fn() {
      open_connection(host, port, password, db, timeout_ms, max_reply_bytes)
    },
    error=RedisError::Connect("connection timed out"),
  ) catch {
    RedisError::_ as err => raise err
    _ => raise RedisError::Connect("cannot connect to \{host}:\{port}")
  }
}

///|
async fn open_connection(
  host : String,
  port : UInt16,
  password : String?,
  db : Int32?,
  timeout_ms : Int32,
  max_reply_bytes : Int32,
) -> Conn raise RedisError {
  let socket = @socket.Tcp::connect_to_host(host, port~) catch {
    _ => raise RedisError::Connect("cannot connect to \{host}:\{port}")
  }
  let conn : Conn = {
    socket,
    buffer: @buffer.Buffer(),
    pos: 0,
    closed: false,
    timeout_ms,
    max_reply_bytes,
    busy: false,
    borrower: None,
  }
  // Cancellation while awaiting SELECT or AUTH must close the new socket.
  let mut ready = false
  defer (if !ready { conn.close() })
  if password is Some(pw) {
    guard conn.exchange(Command::new(["AUTH", pw])) is Reply::Simple("OK") else {
      raise RedisError::Server("AUTH failed")
    }
  }
  if db is Some(n) {
    guard conn.exchange(Command::new(["SELECT", n.to_string()]))
      is Reply::Simple("OK") else {
      raise RedisError::Server("SELECT failed")
    }
  }
  ready = true
  conn
}

///|
/// Send one command and read one reply. A Redis error is a complete reply;
/// a timeout, cancellation, protocol or transport failure leaves the socket
/// unusable. Never retry automatically: a write may already have taken effect.
pub async fn Conn::call(self : Conn, cmd : Command) -> Reply raise RedisError {
  if self.closed {
    raise RedisError::Io("connection is closed")
  }
  if self.busy {
    raise RedisError::Io("a command is already in progress")
  }
  self.busy = true
  let mut completed = false
  defer {
    self.busy = false
    if !completed {
      self.close()
    }
  }
  let reply = @async.with_timeout(
    self.timeout_ms,
    async fn() { self.exchange(cmd) },
    error=RedisError::Io("command timed out"),
  ) catch {
    RedisError::Server(message) => {
      completed = true
      raise RedisError::Server(message)
    }
    RedisError::_ as err => raise err
    _ => raise RedisError::Io("command failed")
  }
  completed = true
  reply
}

///|
async fn Conn::exchange(self : Conn, cmd : Command) -> Reply raise RedisError {
  let bytes = cmd.encode()
  self.socket.write(bytes) catch {
    _ => raise RedisError::Io("write failed")
  }
  // available() takes an immutable snapshot. Once a bulk header tells us
  // the earliest possible end of the value, avoid copying and decoding every
  // growing partial prefix. We still read and enforce the cap chunk by chunk.
  let needed = Ref(1)
  for ;; {
    let buffered = self.buffer.length() - self.pos
    if buffered >= needed.val {
      let decoded = decode_bounded(
        self.available(),
        self.max_reply_bytes,
        needed~,
      ) catch {
        RespError::Server(m) => {
          self.consume_all()
          raise RedisError::Server(m)
        }
        RespError::Malformed(m) => raise RedisError::Protocol(m)
        RespError::Incomplete => Decoded::Incomplete
      }
      match decoded {
        Decoded::Reply(reply, used) => {
          self.consume(used)
          return reply
        }
        Decoded::Incomplete => ()
      }
    }
    // A complete reply exactly at the cap already returned above. Never
    // append another chunk when the remaining wire-byte budget is exhausted.
    let remaining = self.max_reply_bytes - buffered
    if remaining <= 0 {
      raise RedisError::Protocol("reply exceeds max_reply_bytes")
    }
    let chunk = self.socket.read() catch {
      _ => raise RedisError::Io("read failed")
    }
    match chunk {
      None => raise RedisError::Io("connection closed by server")
      Some(data) => {
        if data.length() > remaining {
          raise RedisError::Protocol("reply exceeds max_reply_bytes")
        }
        if self.pos > 0 {
          self.buffer = @buffer.from_bytes(self.available())
          self.pos = 0
        }
        self.buffer.write_bytesview(data)
      }
    }
  }
}

///|
/// Send a command and ignore a successful reply.
pub async fn Conn::exec(self : Conn, cmd : Command) -> Unit raise RedisError {
  ignore(self.call(cmd))
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed {
    self.closed = true
    self.consume_all()
    @socket.Tcp::close(self.socket)
  }
}

///|
fn Conn::available(self : Conn) -> BytesView {
  self.buffer.to_bytes()[self.pos:]
}

///|
fn Conn::consume(self : Conn, n : Int32) -> Unit {
  self.pos = self.pos + n
  if self.pos >= self.buffer.length() {
    self.buffer = @buffer.Buffer()
    self.pos = 0
  }
}

///|
fn Conn::consume_all(self : Conn) -> Unit {
  self.buffer = @buffer.Buffer()
  self.pos = 0
}

///|
/// A connection to the local Redis used by the test suite.
///
/// These tests are skipped when the server is unreachable: the unit tests above
/// cover the protocol, and this file verifies the integration when a server is
/// present, which is the only honest way to claim "Redis works".
async fn local_conn() -> Conn? {
  Some(Conn::connect()) catch {
    _ => None
  }
}

///|
async test "set, get, delete against a real server" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  conn.exec(Command::new(["SET", "shanhai:test", "v1"])) catch {
    _ => fail("set")
  }
  let got = conn.call(Command::new(["GET", "shanhai:test"])) catch {
    _ => fail("get")
  }
  assert_eq(got.as_string(), Some("v1"))
  let missing = conn.call(Command::new(["GET", "shanhai:absent-key"])) catch {
    _ => fail("get missing")
  }
  assert_eq(missing, Reply::Nil)
  conn.exec(Command::new(["DEL", "shanhai:test"])) catch {
    _ => fail("del")
  }
}

///|
/// A bounded pool of Redis connections.
///
/// A Redis connection is one request/response stream, so concurrent borrowers
/// need separate connections. The pool reuses idle ones and fails fast when
/// none are free, which is the right answer for a cooperative single-threaded
/// runtime: blocking for a connection would stall every other task.
pub struct Pool {
  config : ConnConfig
  max_size : Int32
  mut idle : Array[Conn]
  mut live : Int32
  priv mut closed : Bool
  priv timeout_ms : Int32
  priv max_reply_bytes : Int32
}

///|
/// The connection parameters a pool re-opens with.
pub(all) struct ConnConfig {
  host : String
  port : UInt16
  password : String?
  db : Int32?
}

///|
/// Pool errors.
#derive(Debug)
pub(all) suberror PoolError {
  /// A connection could not be opened or an operation failed.
  Open(RedisError)
  /// Every connection is in use.
  Exhausted
}

///|
/// Build an empty pool. Connections open lazily; each connection uses the
/// same timeout for its handshake and for each subsequent command. The
/// reply budget (default 64 MiB) applies to each reply on each connection.
pub fn Pool::new(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 6379,
  password? : String,
  db? : Int32,
  max_size~ : Int32 = 8,
  timeout_ms~ : Int32 = DEFAULT_TIMEOUT_MS,
  max_reply_bytes~ : Int32 = DEFAULT_MAX_REPLY_BYTES,
) -> Pool {
  {
    config: { host, port, password, db, },
    max_size,
    timeout_ms,
    max_reply_bytes,
    idle: [],
    live: 0,
    closed: false,
  }
}

///|
/// Borrow a connection. The cap includes connections still being opened.
pub async fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  if self.closed {
    raise PoolError::Open(RedisError::Io("pool is closed"))
  }
  while self.idle.pop() is Some(conn) {
    if !conn.closed {
      conn.borrower = Some(self)
      return conn
    }
    self.live = self.live - 1
  }
  if self.live >= self.max_size {
    raise PoolError::Exhausted
  }
  // Reserve before yielding to the socket. A cancelled dial has no result to
  // release, so unwind its reservation here, including during shutdown.
  self.live = self.live + 1
  let mut handed_out = false
  defer (if !handed_out { self.live = self.live - 1 })
  let conn = Conn::connect(
    host=self.config.host,
    port=self.config.port,
    password?=self.config.password,
    db?=self.config.db,
    timeout_ms=self.timeout_ms,
    max_reply_bytes=self.max_reply_bytes,
  ) catch {
    e => raise PoolError::Open(e)
  }
  if self.closed {
    conn.close()
    raise PoolError::Open(RedisError::Io("pool is closed"))
  }
  conn.borrower = Some(self)
  handed_out = true
  conn
}

///|
/// Return a borrowed connection once, to its own pool. A closed or busy
/// socket, or one returned during shutdown, must not re-enter the idle list.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  guard conn.borrower is Some(owner) && physical_equal(owner, self) else {
    return
  }
  conn.borrower = None
  if self.closed || conn.closed || conn.busy {
    conn.close()
    self.live = self.live - 1
  } else {
    self.idle.push(conn)
  }
}

///|
/// Run a callback with a borrowed connection and return its result.
/// The connection is released before control returns to the caller. Do not
/// return the borrowed connection, retain it in the result, or use it after
/// the callback returns. A failed or cancelled callback retires its socket.
/// Operation errors use the existing PoolError::Open wrapper so callers can
/// inspect the Redis cause.
pub async fn[T] Pool::run(
  self : Pool,
  body : async (Conn) -> T raise RedisError,
) -> T raise PoolError {
  let conn = self.acquire()
  let mut completed = false
  defer {
    if !completed {
      conn.close()
    }
    self.release(conn)
  }
  let result = body(conn) catch { err => raise PoolError::Open(err) }
  completed = true
  result
}

///|
/// Refuse new acquisitions and close idle sockets. Pending opens and current
/// borrowers remain counted until their tasks unwind or return the socket.
pub fn Pool::close(self : Pool) -> Unit {
  self.closed = true
  for conn in self.idle {
    conn.close()
  }
  self.live = self.live - self.idle.length()
  self.idle = []
}

///|
async test "redis pool reuses a connection against a real server" {
  let pool = Pool::new(max_size=2)
  defer pool.close()
  let first = pool.acquire() catch { _ => return }
  pool.release(first)
  assert_eq(pool.idle.length(), 1)
  let second = pool.acquire() catch { _ => fail("acquire 2") }
  // The same connection comes back, so the idle list drains.
  assert_eq(pool.idle.length(), 0)
  pool.release(second)
}
