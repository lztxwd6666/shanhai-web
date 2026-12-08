///|
/// Serialize a request head (request line and headers) into `buf`.
///
/// The body is not written: streaming bodies are the connection's job.
/// `Host` must already be present in `headers`; this function does not invent it.
pub fn encode_request_head(
  buf : @buffer.Buffer,
  verb : Method,
  target : StringView,
  version : Version,
  headers : Headers,
) -> Unit {
  buf.write_string_utf8(verb.text())
  buf.write_string_utf8(" ")
  buf.write_string_utf8(target)
  buf.write_string_utf8(" ")
  buf.write_string_utf8(version.text())
  buf.write_string_utf8("\r\n")
  headers.each(fn(name, value) {
    buf.write_string_utf8(name)
    buf.write_string_utf8(": ")
    buf.write_string_utf8(value)
    buf.write_string_utf8("\r\n")
  })
  buf.write_string_utf8("\r\n")
}

///|
/// Serialize a complete response — head and body — for a fixed-size body.
///
/// The caller is responsible for having already chosen `Transfer-Encoding` or
/// omit framing headers; this helper adds `Content-Length` only when neither is
/// present. HEAD requests produce the head a GET would produce, with no body.
pub fn encode_response(
  buf : @buffer.Buffer,
  response : Response,
  version : Version,
  verb : Method,
) -> Unit {
  response.write_head(buf, version, verb)
  match verb {
    Head => ()
    _ =>
      // RFC 9110 §15.3.5 / §15.4.5: 1xx, 204, and 304 never carry content, even
      // if a handler attached bytes to the value. Suppressing here keeps the
      // wire message valid instead of turning a handler bug into a desync.
      if response.status().allows_body() {
        match response.body() {
          Empty => ()
          Bytes(b) => buf.write_bytesview(b)
        }
      }
  }
}

///|
/// Parse a request head and encode a response in one shot — used by tests and
/// by the conformance corpus to compare against recorded exchanges.
pub fn respond_to(
  raw_request : BytesView,
  handler : (Request) -> Response,
) -> Bytes raise ParseError {
  let request = match parse_head(raw_request, limits=default_limits) {
    Complete(req, _) => req
    Incomplete => raise ParseError::UnexpectedEof
  }
  let response = handler(request)
  let buf = @buffer.Buffer()
  encode_response(buf, response, request.version(), request.verb())
  buf.to_bytes()
}

///|
test "encode request head" {
  let h = Headers::new()
  h.add("Host", "example.com")
  h.add("Accept", "text/plain")
  let buf = @buffer.Buffer()
  encode_request_head(buf, Get, "/x?y=1", Http11, h)
  assert_eq(
    @utf8.decode(buf.to_bytes()),
    "GET /x?y=1 HTTP/1.1\r\nHost: example.com\r\nAccept: text/plain\r\n\r\n",
  )
}

///|
test "respond to" {
  let raw = b"GET /ping HTTP/1.1\r\nHost: a\r\n\r\n"
  let out = respond_to(raw, fn(_req) {
    Response::builder(200).with_text("pong")
  })
  let text = @utf8.decode(out)
  // `Date` is mandatory (RFC 9110 §6.6.1) and its value is the current clock,
  // so the assertion is on the shape, not on a frozen timestamp.
  assert_true(text.has_prefix("HTTP/1.1 200 OK\r\n"), msg=text)
  assert_true(text.contains("Date: "), msg=text)
  assert_true(text.has_suffix("\r\nContent-Length: 4\r\n\r\npong"), msg=text)
}

///|
test "respond head has no body" {
  let raw = b"HEAD /ping HTTP/1.1\r\nHost: a\r\n\r\n"
  let out = respond_to(raw, fn(_req) {
    Response::builder(200).with_text("pong")
  })
  let text = @utf8.decode(out)
  assert_true(text.has_prefix("HTTP/1.1 200 OK\r\n"), msg=text)
  assert_true(text.has_suffix("\r\nContent-Length: 4\r\n\r\n"), msg=text)
  assert_false(text.has_suffix("pong"), msg=text)
}
