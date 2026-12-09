///|
/// Response splitting: a CR/LF in an outbound header value can never reach the
/// wire. `Headers::add`/`set`/`from_array` reject it at construction with an
/// abort, which is untestable in-process, so the predicate they share is
/// asserted directly here.
///
/// Before this, `set` accepted the value and the serializer skipped it, so a
/// handler believed it set `X-Evil` while the client received nothing. Silent
/// drop is harder to debug than a loud failure, so the header API now rejects
/// an invalid field at construction (CONVENTIONS.md §5: an internal invariant
/// may abort; peer input may not — and a header a handler builds is not peer
/// input).
test "a CRLF header value is rejected by the validator" {
  assert_false(valid_field_value("a\r\nX-Injected: yes"))
  assert_false(valid_field_value("a\nb"))
  assert_false(valid_field_value("a\rb"))
  assert_true(valid_field_value("fine"))
}

///|
test "a CRLF header name is rejected by the validator" {
  assert_false(valid_field_name("X\r\nInjected"))
  assert_false(valid_field_name("X Injected"))
  assert_true(valid_field_name("X-Ok"))
}

///|
test "valid headers still pass and serialize" {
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
