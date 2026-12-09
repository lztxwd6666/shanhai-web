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

///|
/// A transport that hands out one byte per read.
///
/// This forces every head to span thousands of refills, exercising the
/// incremental terminator scan in `read_head` the same way a slow or
/// packet-fragmented client would.
struct DripTransport {
  input : Bytes
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn DripTransport::new(input : Bytes) -> DripTransport {
  { input, pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for DripTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for DripTransport with fn read_some(self, max_len~) {
  ignore(max_len)
  if self.pos >= self.input.length() {
    return None
  }
  let out = self.input[self.pos:self.pos + 1].to_owned()
  self.pos = self.pos + 1
  Some(out)
}

///|
pub impl Transport for DripTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for DripTransport with fn close(_self) {

}

///|
async test "drip-fed head parses the same as a single read" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let raw = b"POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello"
  let drip = DripTransport::new(raw)
  let transport : &Transport = drip
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  let text = @utf8.decode_lossy(drip.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 200 OK\r\n"))
  assert_true(text.has_suffix("hello"))
}
