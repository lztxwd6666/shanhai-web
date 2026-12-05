///|
/// A response to be written to the wire.
///
/// The body is an enum so the framework can express "fixed bytes", "stream from
/// a function", or "no body" without boxing allocations. The server layer owns
/// streaming; this package only describes the value.
pub struct Response {
  status : Status
  headers : Headers
  body : Body
}

///|
/// The shape of a response body.
pub(all) enum Body {
  /// No body (also used for HEAD responses).
  Empty
  /// A complete body already in memory.
  Bytes(Bytes)
}

///|
pub fn Response::new(status : Status) -> Response {
  { status, headers: Headers::new(), body: Empty, }
}

///|
pub fn Response::builder(status : Int32) -> Response {
  Response::new(Status::of(status))
}

///|
pub fn Response::with_body(self : Response, body : Bytes) -> Response {
  { status: self.status, headers: self.headers, body: Bytes(body), }
}

///|
pub fn Response::with_text(self : Response, text : StringView) -> Response {
  self.with_body(@utf8.encode(text))
}

///|
pub fn Response::with_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = Headers::from_array(self.headers.fields.copy())
  headers.add(name, value)
  { status: self.status, headers, body: self.body, }
}

///|
pub fn Response::status(self : Response) -> Status {
  self.status
}

///|
pub fn Response::headers(self : Response) -> Headers {
  self.headers
}

///|
pub fn Response::body(self : Response) -> Body {
  self.body
}

///|
/// The byte length of the body when it is known, or `None` for a streamed body.
pub fn Response::content_length(self : Response) -> Int64? {
  match self.body {
    Empty => Some(0)
    Bytes(b) => Some(b.length().to_int64())
  }
}

///|
/// Write the status line and headers (but not the body) to a buffer,
/// using `content_length` when the body length is known.
pub fn Response::write_head(
  self : Response,
  buf : @buffer.Buffer,
  version : Version,
  verb : Method,
) -> Unit {
  buf.write_string_utf8(version.text())
  buf.write_byte(b' ')
  buf.write_string_utf8(self.status.code.to_string())
  buf.write_byte(b' ')
  buf.write_string_utf8(self.status.reason)
  buf.write_string_utf8("\r\n")
  // `verb` is reserved for future per-method header rules (e.g. HEAD semantics).
  ignore(verb)
  for f in self.headers.fields {
    let (name, value) = f
    buf.write_string_utf8(name)
    buf.write_string_utf8(": ")
    buf.write_string_utf8(value)
    buf.write_string_utf8("\r\n")
  }
  match self.content_length() {
    Some(len) =>
      if !self.headers.contains("Content-Length") &&
        !self.headers.contains("Transfer-Encoding") {
        buf.write_string_utf8("Content-Length: ")
        buf.write_string_utf8(len.to_string())
        buf.write_string_utf8("\r\n")
      }
    None => ()
  }
  buf.write_string_utf8("\r\n")
}

///|
test "response serialization" {
  let res = Response::builder(200)
    .with_text("hi")
    .with_header("Content-Type", "text/plain")
  let buf = @buffer.Buffer()
  res.write_head(buf, Http11, Get)
  let head = @utf8.decode(buf.to_bytes())
  assert_true(head.has_prefix("HTTP/1.1 200 OK\r\n"))
  assert_true(head.contains("Content-Type: text/plain\r\n"))
  assert_true(head.contains("Content-Length: 2\r\n"))
  assert_true(head.has_suffix("\r\n\r\n"))
}

///|
test "head response has no content length from accessor" {
  let res = Response::builder(204)
  assert_eq(res.content_length(), Some(0))
  assert_false(Status::of(204).allows_body())
}
