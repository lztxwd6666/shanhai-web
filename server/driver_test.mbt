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

///|
/// A chunked body larger than one socket read must complete.
///
/// `decode_chunked` used to restart at offset 0 on every refill, so any chunk
/// bigger than the 8 KiB read size was re-decoded from the beginning forever:
/// the request never completed. This is a 128 KiB chunk (0x20000), split across
/// many reads by the scripted transport.
async test "chunked body larger than one read completes" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let n = 131072
  let body = @buffer.Buffer()
  body.write_string_utf8("20000\r\n")
  for _ in 0..<n {
    body.write_byte(b'x')
  }
  body.write_string_utf8("\r\n0\r\n\r\n")
  let head = b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"
  let scripted = ScriptedTransport::new(head + body.to_bytes())
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 200 OK"), msg=text[:80])
  assert_true(text.length() > n, msg="got \{text.length()}")
}

///|
/// Several chunks, with read boundaries landing inside chunk data, still
/// decode to their concatenation.
async test "multiple chunked pieces reassemble" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let body = @buffer.Buffer()
  // Three chunks of 5000 bytes (0x1388), just under one read each.
  for _ in 0..<3 {
    body.write_string_utf8("1388\r\n")
    for _ in 0..<5000 {
      body.write_byte(b'y')
    }
    body.write_string_utf8("\r\n")
  }
  body.write_string_utf8("0\r\n\r\n")
  let head = b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"
  let scripted = ScriptedTransport::new(head + body.to_bytes())
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 200 OK"), msg=text[:80])
  // 15000 bytes of body echoed back.
  assert_true(text.length() > 15000, msg="got \{text.length()}")
}

///|
/// A 204 handler that keeps its body must not write that body.
///
/// Writing it desyncs keep-alive: the client parses the body bytes as the start
/// of the next response. The wire form of a 204 is head only, then the next
/// response begins immediately.
async test "204 response writes no body and keeps the connection framed" {
  let app = @web.App::new()
  let app = app.get("/reset", _ => @web.Response::text("LEAK").status(204)) catch {
    _ => fail("route")
  }
  let app = app.get("/next", _ => @web.Response::text("ok")) catch {
    _ => fail("route")
  }
  let (output, _) = drive(
    app, b"GET /reset HTTP/1.1\r\nHost: a\r\n\r\nGET /next HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let text = @utf8.decode_lossy(output)
  assert_false(text.contains("LEAK"), msg=text)
  // Both responses must be present and the second must start right after the
  // 204 head's blank line.
  // The 204 head ends with a blank line, and the very next bytes are the next
  // response's status line. Any body byte would appear between them.
  let reset_at = match text.find("HTTP/1.1 204 No Content") {
    Some(i) => i
    None => fail("missing 204")
  }
  let next_at = match text.find("HTTP/1.1 200 OK") {
    Some(i) => i
    None => fail("missing 200")
  }
  let between = text[reset_at:next_at]
  assert_true(between.has_suffix("\r\n\r\n"), msg=between)
}

///|
/// A 304 must not carry Content-Length or a body.
async test "304 response has no length and no body" {
  let app = @web.App::new()
  let app = app.get("/cached", _ => @web.Response::text("STALE").status(304)) catch {
    _ => fail("route")
  }
  let (output, _) = drive(app, b"GET /cached HTTP/1.1\r\nHost: a\r\n\r\n")
  let text = @utf8.decode_lossy(output)
  assert_true(text.has_prefix("HTTP/1.1 304 Not Modified\r\n"), msg=text)
  assert_false(text.contains("STALE"), msg=text)
  assert_false(text.contains("Content-Length"), msg=text)
}

///|
/// A chunked body must obey the route's body limit, not just the global default.
///
/// `Framing::Chunked` has no Content-Length to pre-check, so the limit has to be
/// enforced while decoding; otherwise a route that declares a small cap accepts
/// an arbitrarily large chunked upload.
async test "chunked body respects the per-route cap" {
  let app = @web.App::new()
  let app = app.post(
    "/upload",
    req => @web.Response::text(req.body().length().to_string()),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  // 6 bytes in one chunk, over the 4-byte cap.
  let (output, _) = drive(
    app, b"POST /upload HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n6\r\nabcdef\r\n0\r\n\r\n",
  )
  let text = @utf8.decode_lossy(output)
  assert_true(text.has_prefix("HTTP/1.1 413"), msg=text)
}

///|
/// An origin server sends `Date` on a normal response (RFC 9110 §6.6.1).
async test "responses carry a Date header" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("hi")) catch {
    _ => fail("route")
  }
  let (output, _) = drive(app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  let text = @utf8.decode_lossy(output)
  assert_true(text.contains("\r\nDate: "), msg=text)
  // IMF-fixdate ends in GMT and is followed by the header terminator.
  assert_true(text.contains(" GMT\r\n"), msg=text)
}
