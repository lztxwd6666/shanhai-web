///|
/// 205 Reset Content must not carry content (RFC 9110 §15.3.6). It was treated
/// as body-allowed, so a handler could attach a body and a Content-Length.
test "205 is bodyless" {
  assert_false(Status::of(205).allows_body())
}

///|
test "a 205 with an attached body writes none" {
  let res = Response::builder(205).with_text("must not appear")
  let buf = @buffer.Buffer()
  encode_response(buf, res, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("must not appear"), msg=wire)
  assert_false(wire.contains("Content-Length"), msg=wire)
}
