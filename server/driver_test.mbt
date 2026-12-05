///|
/// A scripted transport: hands out a fixed byte sequence, records writes.
struct ScriptedTransport {
  input : @buffer.Buffer
  mut pos : Int32
  output : @buffer.Buffer
  mut closed : Bool
}

///|
fn ScriptedTransport::new(input : Bytes) -> ScriptedTransport {
  {
    input: @buffer.from_bytes(input),
    pos: 0,
    output: @buffer.Buffer(),
    closed: false,
  }
}

///|
pub impl Transport for ScriptedTransport with fn read_some(self, max_len~) {
  let remaining = self.input.length() - self.pos
  if remaining <= 0 {
    return None
  }
  let take = if remaining < max_len { remaining } else { max_len }
  let out = self.input.to_bytes()[self.pos:self.pos + take].to_owned()
  self.pos = self.pos + take
  Some(out)
}

///|
pub impl Transport for ScriptedTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for ScriptedTransport with fn close(self) {
  self.closed = true
}

///|
/// Drive one request through the connection loop.
async fn drive(app : @web.App, input : Bytes) -> (Bytes, Bool) {
  let scripted = ScriptedTransport::new(input)
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  // Mirror the server loop: the connection is closed when the driver returns.
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  (scripted.output.to_bytes(), scripted.closed)
}

///|
async test "driver answers a GET" {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hi")) catch {
    _ => fail("route")
  }
  let (output, _) = drive(app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  let text = @utf8.decode_lossy(output)
  assert_true(text.has_prefix("HTTP/1.1 200 OK\r\n"))
  assert_true(text.has_suffix("\r\n\r\nhi"))
}

///|
async test "driver reads a body" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let (output, _) = drive(
    app, b"POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let text = @utf8.decode_lossy(output)
  assert_true(text.has_suffix("hello"))
}

///|
async test "driver handles chunked body" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let (output, _) = drive(
    app, b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
  )
  assert_true(@utf8.decode_lossy(output).has_suffix("hello"))
}

///|
async test "driver answers 400 on malformed head" {
  let app = @web.App::new()
  let (output, _) = drive(app, b"NOT A REQUEST\r\n\r\n")
  assert_true(@utf8.decode_lossy(output).has_prefix("HTTP/1.1 400"))
}

///|
async test "driver handles two pipelined requests" {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("one")) catch {
    _ => fail("route")
  }
  let (output, _) = drive(
    app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let text = @utf8.decode_lossy(output)
  let count = text.split("HTTP/1.1 200 OK").count() - 1
  assert_eq(count, 2)
}

///|
async test "driver stops after a close-marked request" {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("x")) catch {
    _ => fail("route")
  }
  // A second pipelined request after `Connection: close` must not be served.
  let (output, _) = drive(
    app, b"GET / HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let count = @utf8.decode_lossy(output).split("HTTP/1.1 200 OK").count() - 1
  assert_eq(count, 1)
}

///|
async test "driver closes the transport" {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("x")) catch {
    _ => fail("route")
  }
  let (_, closed) = drive(app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  assert_true(closed)
}
