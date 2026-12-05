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
