///|
/// Response splitting: a CR/LF in an outbound header value must never reach the
/// wire, even when the value arrives through a path that skips `Headers::set`.
test "outbound header value with CRLF is dropped" {
  let r = Response::builder(200)
    .with_body(b"x")
    .with_header("X-Evil", "a\r\nX-Injected: yes")
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("X-Injected"))
  assert_false(wire.contains("X-Evil"))
}

///|
test "outbound header name with CRLF is dropped" {
  // Build the response through the public API; `Headers::from_array` is the
  // path a handler could use to smuggle an unvalidated name in.
  let headers = Headers::from_array([("X\r\nInjected", "1"), ("X-Ok", "1")])
  let r = Response::new(Status::of(200))
  let buf = @buffer.Buffer()
  // Directly serialize the crafted header map via a response that carries it.
  let crafted = Response::with_headers(r, headers).with_body(b"x")
  crafted.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("Injected"))
  assert_true(wire.contains("X-Ok: 1"))
}

///|
test "valid headers still pass" {
  let r = Response::builder(200).with_header("X-Ok", "fine").with_body(b"x")
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  assert_true(@utf8.decode_lossy(buf.to_bytes()).contains("X-Ok: fine\r\n"))
}

///|
test "204 has no Content-Length" {
  let r = Response::builder(204)
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("Content-Length"))
}

///|
/// Framing is owned by the serializer: two handler-supplied Content-Length
/// values are a framing desync (RFC 9110 §8.6), so both are dropped and the
/// real body length is emitted once.
test "duplicate Content-Length is collapsed to one" {
  let headers = Headers::from_array([
    ("Content-Length", "5"),
    ("Content-Length", "6"),
  ])
  let r = Response::with_headers(Response::builder(200), headers)
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  let count = wire.split("Content-Length:").count() - 1
  assert_eq(count, 1)
  assert_true(wire.contains("Content-Length: 0"))
}

///|
/// A handler-supplied Transfer-Encoding is dropped with the Content-Length;
/// the serializer frames the empty body itself (RFC 9112 §6.3).
test "Content-Length with Transfer-Encoding is dropped" {
  let headers = Headers::from_array([
    ("Content-Length", "5"),
    ("Transfer-Encoding", "chunked"),
  ])
  let r = Response::with_headers(Response::builder(200), headers)
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_true(wire.contains("Content-Length: 0"))
  assert_false(wire.contains("Transfer-Encoding"))
}
