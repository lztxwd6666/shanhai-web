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
