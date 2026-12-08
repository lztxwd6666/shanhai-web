///|
/// A streamed response must reach the wire as chunked frames, in order, and be
/// terminated by the zero chunk.
async test "streamed body is chunked on the wire" {
  let app = @web.App::new()
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"one")
      @web.BodySink::write(sink, b"two")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sse HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  // The governing header must be in the head, before the blank line. A header
  // written after it lands in the body and the client reads the chunk framing
  // as payload.
  let head = match out.find("\r\n\r\n") {
    Some(i) => out[:i]
    None => out
  }
  // `head` stops before the blank line, so the last field has no trailing CRLF.
  assert_true(head.contains("Transfer-Encoding: chunked"))
  assert_true(out.contains("3\r\none\r\n"))
  assert_true(out.contains("3\r\ntwo\r\n"))
  assert_true(out.has_suffix("0\r\n\r\n"))
  // TE and CL are mutually exclusive on the wire (RFC 9112 §6.1); a streamed
  // response must not also advertise a length.
  assert_false(head.contains("Content-Length"))
}

///|
async test "HEAD drops a streamed body" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"never")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"HEAD /s HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("never"))
}

///|
async test "streamed response carries exactly one Transfer-Encoding" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) { @web.BodySink::end(sink) })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /s HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  let count = out.split("Transfer-Encoding:").count() - 1
  assert_eq(count, 1)
  // TE and CL are mutually exclusive (RFC 9112 §6.1). The driver puts TE in the
  // serializer's `extra` list, which the old `Content-Length` check could not
  // see, so a streamed response also advertised `Content-Length: 0`.
  assert_false(out.contains("Content-Length"))
}

///|
async test "an HTTP/1.0 peer does not receive chunked framing" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"plain")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /s HTTP/1.0\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("Transfer-Encoding"))
  assert_true(out.has_suffix("plain"))
}
