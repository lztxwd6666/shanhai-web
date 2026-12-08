///|
/// The status line is written from public values (`Status::new`), so a reason
/// phrase containing CRLF is a response-splitting primitive (CWE-113), and a
/// code outside 3 digits is not a valid status-code (RFC 9112 §4).

///|
test "a CRLF in the reason phrase cannot inject a header" {
  let res = Response::new(Status::new(200, "OK\r\nX-Evil: 1"))
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("X-Evil"), msg=wire)
  assert_true(wire.has_prefix("HTTP/1.1 200 OK\r\n"), msg=wire)
}

///|
test "a non-3-digit status code is replaced by 500" {
  let res = Response::new(Status::new(1000, "weird"))
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_true(wire.has_prefix("HTTP/1.1 500 "), msg=wire)
}

///|
test "a status code below 100 is replaced by 500" {
  let res = Response::new(Status::new(99, "weird"))
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_true(wire.has_prefix("HTTP/1.1 500 "), msg=wire)
}
