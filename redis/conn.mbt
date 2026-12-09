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
}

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
/// Connect to `host:port`, optionally authenticating and selecting a database.
pub async fn Conn::connect(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 6379,
  password? : String,
  db? : Int32,
) -> Conn raise RedisError {
  let socket = @socket.Tcp::connect_to_host(host, port~) catch {
    _ => raise RedisError::Connect("cannot connect to \{host}:\{port}")
  }
  let conn : Conn = { socket, buffer: @buffer.Buffer(), pos: 0, closed: false, }
  match password {
    Some(pw) =>
      match conn.call(Command::new(["AUTH", pw])) {
        Reply::Simple(_) => ()
        _ => {
          conn.close()
          raise RedisError::Server("AUTH failed")
        }
      }
    None => ()
  }
  match db {
    Some(n) =>
      match conn.call(Command::new(["SELECT", n.to_string()])) {
        Reply::Simple(_) => ()
        _ => {
          conn.close()
          raise RedisError::Server("SELECT failed")
        }
      }
    None => ()
  }
  conn
}

///|
/// Send one command and read one reply.
pub async fn Conn::call(self : Conn, cmd : Command) -> Reply raise RedisError {
  if self.closed {
    raise RedisError::Io("connection is closed")
  }
  let bytes = cmd.encode()
  self.socket.write(bytes) catch {
    _ => raise RedisError::Io("write failed")
  }
  for ;; {
    let available = self.available()
    if available.length() > 0 {
      let decoded = decode(available) catch {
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
    let chunk = self.socket.read() catch {
      _ => raise RedisError::Io("read failed")
    }
    match chunk {
      None => raise RedisError::Io("connection closed by server")
      Some(data) => self.buffer.write_bytesview(data)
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
  /// A connection could not be opened.
  Open(RedisError)
  /// Every connection is in use.
  Exhausted
}

///|
/// Build an empty pool; connections open lazily.
pub fn Pool::new(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 6379,
  password? : String,
  db? : Int32,
  max_size~ : Int32 = 8,
) -> Pool {
  { config: { host, port, password, db, }, max_size, idle: [], live: 0, }
}

///|
/// Take a connection, opening one when the pool has room.
///
/// A connection that closed while idle is dropped rather than handed out: it
/// frees its slot and the pool tries again, the same rule the SQLite and
/// PostgreSQL pools apply.
pub async fn Pool::acquire(self : Pool) -> Conn raise PoolError {
  match self.idle.pop() {
    Some(conn) =>
      if conn.closed {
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
          host=self.config.host,
          port=self.config.port,
          password?=self.config.password,
          db?=self.config.db,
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
/// A closed connection is dropped rather than stored: storing it would hand a
/// dead handle to the next borrower.
pub fn Pool::release(self : Pool, conn : Conn) -> Unit {
  if conn.closed {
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
/// Run an async `body` with a connection, always returning it.
///
/// A body that fails leaves the connection closed rather than reused: a
/// connection that errored mid-command cannot be trusted to be at a message
/// boundary.
pub async fn Pool::run(
  self : Pool,
  body : async (Conn) -> Unit raise RedisError,
) -> Unit raise PoolError {
  let conn = self.acquire()
  let failed = try {
    body(conn)
    false
  } catch {
    _ => true
  }
  if failed {
    conn.close()
    self.live = self.live - 1
  } else {
    self.release(conn)
  }
}

///|
pub fn Pool::close(self : Pool) -> Unit {
  for conn in self.idle {
    conn.close()
  }
  self.idle = []
  self.live = 0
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
