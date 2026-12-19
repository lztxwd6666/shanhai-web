///|
/// White-box pins for the one response head writer.
///
/// `http/response.mbt::Response::write_head_with` is the only place the status
/// line, the field rules, the `Date` fill-in, and the framing rules live. The
/// HTTP/1.x encode helper and the connection driver are callers, not copies.
/// These tests are byte-level on purpose: the point of the merge is that the
/// bytes do not change.

///|
test "the encode helper and the writer produce the same head" {
  // Pin Date so the two independent head writes cannot straddle a second
  // boundary and fill in different clock values on a slow runner (e.g. wasm).
  let res = Response::builder(200)
    .with_text("hi")
    .with_header("Content-Type", "text/plain")
    .with_header("Date", "Sun, 06 Nov 1994 08:49:37 GMT")
  let via_writer = @buffer.Buffer()
  res.write_head(via_writer, Http11, Get)
  let via_encoder = @buffer.Buffer()
  // `encode_response` writes the head and then the wire body; strip the body.
  encode_response(via_encoder, res, Http11, Get)
  let head_bytes = via_writer.to_bytes()
  let full = via_encoder.to_bytes()
  assert_true(full.length() > head_bytes.length())
  assert_eq(full[:head_bytes.length()], head_bytes)
}

///|
test "a streamed head carries no Content-Length, even when extra adds TE" {
  // The driver passes `Transfer-Encoding: chunked` through `extra`; the writer
  // must not also emit `Content-Length` for a body it describes as fixed bytes.
  let res = Response::builder(200).with_text("x")
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[("Transfer-Encoding", "chunked")])
  let head = @utf8.decode_lossy(buf.to_bytes())
  assert_true(head.contains("Transfer-Encoding: chunked\r\n"), msg=head)
  assert_false(head.contains("Content-Length"), msg=head)
}

///|
test "extra fields land before the terminating blank line" {
  let res = Response::builder(200)
  let buf = @buffer.Buffer()
  res.write_head_with(buf, Http11, Get, extra=[("Set-Cookie", "a=1")])
  let head = @utf8.decode_lossy(buf.to_bytes())
  // The blank line is the end of the head; a field appended after it would be
  // read as body bytes. `Date` is filled in after `extra`, so the marker is
  // that no field follows the one blank line and the head ends there.
  let (before_end, after_end) = match head.find("\r\n\r\n") {
    Some(i) => (head[:i], head[i + 4:])
    None => fail("no head terminator")
  }
  assert_true(before_end.contains("Set-Cookie: a=1"), msg=head)
  assert_eq(after_end, "", msg=head)
}

///|
test "a 204 keeps no Content-Length even with a body attached" {
  let res = Response::builder(204).with_text("ignored")
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let head = @utf8.decode_lossy(buf.to_bytes())
  assert_true(head.has_prefix("HTTP/1.1 204 No Content\r\n"), msg=head)
  assert_false(head.contains("Content-Length"), msg=head)
}

///|
test "a HEAD head still advertises the GET length" {
  let res = Response::builder(200).with_text("pong")
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Head)
  let head = @utf8.decode_lossy(buf.to_bytes())
  assert_true(head.contains("Content-Length: 4\r\n"), msg=head)
}
