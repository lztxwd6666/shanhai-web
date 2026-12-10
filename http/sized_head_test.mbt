///|
/// Count the `Content-Length` fields in a serialized head, whatever their
/// spelling. Two of them are a framing conflict (RFC 9112 §6.1) and a
/// request-smuggling surface.
fn count_length_fields(head : String) -> Int32 {
  let mut count = 0
  for line in head.split("\r\n") {
    let colon = match line.find(":") {
      Some(i) => i
      None => continue
    }
    if ascii_eq_ignore_case(line[:colon], "Content-Length") {
      count = count + 1
    }
  }
  count
}

///|
/// The driver may know the body length before the body exists. When it says so
/// through `extra`, the serializer must not derive a second length from the
/// (empty) in-memory body: two `Content-Length` fields are a framing conflict
/// (RFC 9112 §6.1) and a request-smuggling surface.
test "driver-supplied Content-Length wins over the derived one" {
  let res = Response::builder(200)
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[("Content-Length", "5")])
  let head = @utf8.decode(buf.to_bytes())
  assert_eq(count_length_fields(head), 1)
  assert_true(head.contains("Content-Length: 5\r\n"), msg=head)
  assert_false(head.contains("Content-Length: 0\r\n"), msg=head)
}

///|
/// The derived length is still the driver's to suppress for a bodyless
/// status: RFC 9110 §8.6 forbids a `Content-Length` on a 204.
test "a bodyless status carries no Content-Length" {
  let res = Response::builder(204)
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[])
  let head = @utf8.decode(buf.to_bytes())
  assert_eq(count_length_fields(head), 0)
}

///|
/// A length in `extra` is matched case-insensitively: a driver that spells the
/// field `content-length` must suppress the derived one too.
test "a lower-case driver Content-Length suppresses the derived one" {
  let res = Response::builder(200)
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[("content-length", "7")])
  let head = @utf8.decode(buf.to_bytes())
  assert_eq(count_length_fields(head), 1)
  assert_true(head.contains("content-length: 7\r\n"), msg=head)
}

///|
/// A chunked stream and a declared length are mutually exclusive framing
/// (RFC 9112 §6.1). The transfer coding in `extra` already suppresses the
/// derived length; that behaviour must survive the new check.
test "a chunked stream keeps exactly one framing field" {
  let res = Response::builder(200)
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[("Transfer-Encoding", "chunked")])
  let head = @utf8.decode(buf.to_bytes())
  assert_true(head.contains("Transfer-Encoding: chunked\r\n"), msg=head)
  assert_eq(count_length_fields(head), 0)
}
