///|
/// Gap tests: behavior required by RFC 9110 that the implementation did not
/// provide. Each test is named for the clause it pins, so a regression reads
/// as a standards break rather than a generic failure.

// ---------------------------------------------------------------------------
// RFC 9110 §5.5 — field values
// ---------------------------------------------------------------------------

///|
test "a field value with a bare control character is rejected" {
  // CTL other than HTAB is not allowed in a field value (RFC 9110 §5.5).
  assert_false(valid_field_value("a\u{1}b"))
  assert_false(valid_field_value("a\u{7f}b"))
  assert_true(valid_field_value("a\tb"))
}

///|
test "leading OWS of a field value is stripped, not one space" {
  // The value is everything after the colon with OWS removed (RFC 9110 §5.5).
  // A server that only removes one space leaks "\u{20}" or "\t" into the value,
  // and a token comparison then fails against a perfectly valid request.
  let raw = b"GET / HTTP/1.1\r\nHost: a\r\nX-Tab:\tvalue\r\nX-Spaces:   value\r\n\r\n"
  match parse_head(raw, limits=default_limits) {
    Complete(req, _) => {
      assert_eq(req.header("x-tab"), Some("value"))
      assert_eq(req.header("x-spaces"), Some("value"))
    }
    Incomplete => fail("expected complete")
  }
}

///|
test "trailing OWS of a field value is stripped" {
  let raw = b"GET / HTTP/1.1\r\nHost: a\r\nX: value \t \r\n\r\n"
  match parse_head(raw, limits=default_limits) {
    Complete(req, _) => assert_eq(req.header("x"), Some("value"))
    Incomplete => fail("expected complete")
  }
}

///|
test "a field value containing a horizontal tab is accepted and preserved" {
  // HTAB is allowed inside the value; only leading/trailing OWS is stripped.
  let raw = b"GET / HTTP/1.1\r\nHost: a\r\nX: a\tb\r\n\r\n"
  match parse_head(raw, limits=default_limits) {
    Complete(req, _) => assert_eq(req.header("x"), Some("a\tb"))
    Incomplete => fail("expected complete")
  }
}

// ---------------------------------------------------------------------------
// RFC 9110 §6.6.1 — Date header
// ---------------------------------------------------------------------------

///|
test "the server adds a Date header to every response" {
  let res = Response::builder(200).with_text("hi")
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let head = @utf8.decode_lossy(buf.to_bytes())
  assert_true(head.contains("Date: "), msg=head)
  // IMF-fixdate: `Sun, 06 Nov 1994 08:49:37 GMT`.
  let date = match head.find("Date: ") {
    Some(i) => head[i + 6:i + 6 + 29]
    None => ""
  }
  assert_true(date.has_suffix(" GMT"), msg=date)
  assert_true(parse_http_date(date) is Some(_), msg=date)
}

///|
test "a response that already carries Date is not given a second one" {
  let res = Response::builder(200).with_header(
    "Date", "Sun, 06 Nov 1994 08:49:37 GMT",
  )
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let head = @utf8.decode_lossy(buf.to_bytes())
  let count = head.split("Date: ").count() - 1
  assert_eq(count, 1)
}

// ---------------------------------------------------------------------------
// RFC 9110 §8.6 / §15.3.5 — bodyless statuses
// ---------------------------------------------------------------------------

///|
test "a 304 response never carries Content-Length 0 from the serializer" {
  // 304 carries no message body; the validator-derived length is the only one
  // RFC 9110 §15.4.5 permits, and this serializer emits none.
  let res = Response::builder(304)
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let head = @utf8.decode_lossy(buf.to_bytes())
  assert_false(head.contains("Content-Length"), msg=head)
}

///|
test "a 204 response with an attached body writes no body bytes" {
  // §15.3.5: 204 has no content. A handler that mistakenly attaches one must
  // not put it on the wire.
  let res = Response::builder(204).with_text("must not appear")
  let buf = @buffer.Buffer()
  encode_response(buf, res, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("must not appear"), msg=wire)
  assert_false(wire.contains("Content-Length: 15"), msg=wire)
}

///|
test "a 304 response with an attached body writes no body bytes" {
  let res = Response::builder(304).with_text("must not appear")
  let buf = @buffer.Buffer()
  encode_response(buf, res, Http11, Get)
  let wire = @utf8.decode_lossy(buf.to_bytes())
  assert_false(wire.contains("must not appear"), msg=wire)
}
