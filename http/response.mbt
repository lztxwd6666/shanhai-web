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
/// Borrow a body's bytes, empty for `Empty`. A small convenience that saves a
/// `match` at every call site.
pub fn Body::bytes_of(self : Body) -> Bytes {
  match self {
    Empty => b""
    Bytes(b) => b
  }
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

///|
/// Replace the whole header map. Used by middleware that rewrites headers; the
/// serializer still validates every field on the way out.
pub fn Response::with_headers(self : Response, headers : Headers) -> Response {
  { status: self.status, headers, body: self.body, }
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
  let headers = self.headers.copy()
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
/// The body bytes that belong on the wire for this response and request method.
///
/// A HEAD response, and any bodyless status (1xx/204/304), carries no content
/// even when the value holds bytes — the GET-equivalent body stays available so
/// `Content-Length` can still be derived from it (RFC 9110 §9.3.2, §15.3.5,
/// §15.4.5). Both the HTTP/1.x and HTTP/2 drivers share this rule.
pub fn Response::wire_body(self : Response, verb : Method) -> Bytes {
  if !self.status.allows_body() {
    return b""
  }
  match verb {
    Head => b""
    _ => self.body.bytes_of()
  }
}

///|
/// Whether a reason phrase is legal on the status line.
///
/// `reason-phrase = *( HTAB / SP / VCHAR / obs-text )`: no CR, LF, or other
/// control character (RFC 9112 §4).
fn valid_reason_phrase(reason : StringView) -> Bool {
  for c in reason {
    match c {
      '\t' => ()
      '\r' | '\n' => return false
      _ => if c.to_int() < 0x20 || c.to_int() == 0x7f { return false }
    }
  }
  true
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
  self.write_head_with(buf, version, verb, extra=[])
}

///|
/// Write the head with additional fields that are not on `self.headers`.
///
/// The driver needs this for headers it computes at send time (`Set-Cookie` from
/// the framework's cookie list, `Transfer-Encoding: chunked` for a stream). They
/// must be written *before* the terminating blank line; appending them after it
/// would put them in the body.
pub fn Response::write_head_with(
  self : Response,
  buf : @buffer.Buffer,
  version : Version,
  verb : Method,
  extra~ : Array[(String, String)],
) -> Unit {
  self.serialize_head(buf, version, verb, extra, derive_length=true)
}

///|
/// Write an HTTP/1.x stream head without treating its empty in-memory body
/// as a zero-length representation. A known length also applies to HEAD.
/// An unknown length is chunked only for an HTTP/1.1 body; HTTP/1.0 requires
/// the caller to close the connection after sending the raw bytes.
pub fn Response::write_stream_head(
  self : Response,
  buf : @buffer.Buffer,
  version : Version,
  verb : Method,
  length~ : Int64?,
  cookies~ : Array[String] = [],
) -> Unit {
  let extra : Array[(String, String)] = []
  for cookie in cookies {
    extra.push(("Set-Cookie", cookie))
  }
  if self.status.allows_body() {
    match length {
      Some(n) if n >= 0 => extra.push(("Content-Length", n.to_string()))
      _ =>
        if version is Http11 && verb != Head {
          extra.push(("Transfer-Encoding", "chunked"))
        }
    }
  }
  self.serialize_head(buf, version, verb, extra, derive_length=false)
}

///|
/// The common HTTP/1 status line, field validation, date and framing rules.
fn Response::serialize_head(
  self : Response,
  buf : @buffer.Buffer,
  version : Version,
  verb : Method,
  extra : Array[(String, String)],
  derive_length~ : Bool,
) -> Unit {
  // The status line is built from public values (`Status::new`), so it needs
  // the same validation as a header field: a CR/LF in the reason phrase is
  // response splitting (CWE-113), and a code outside 100–999 is not a valid
  // three-digit status-code (RFC 9112 §4).
  let code = if self.status.code >= 100 && self.status.code <= 999 {
    self.status.code
  } else {
    500
  }
  let reason = if valid_reason_phrase(self.status.reason) {
    self.status.reason
  } else {
    reason_of(code)
  }
  buf.write_string_utf8(version.text())
  buf.write_byte(b' ')
  buf.write_string_utf8(code.to_string())
  buf.write_byte(b' ')
  buf.write_string_utf8(reason)
  buf.write_string_utf8("\r\n")
  // `verb` is reserved for future per-method header rules (e.g. HEAD semantics).
  ignore(verb)
  // Outbound fields are validated, not trusted: a handler may interpolate user
  // input into a header value, and an unvalidated CR/LF there is response
  // splitting (CWE-113). `Headers::set` validates on the way in, but a value can
  // also arrive via `from_array`, so the serializer is the last line of defence.
  // Framing is owned by the serializer. A handler-supplied `Content-Length` or
  // `Transfer-Encoding` is dropped: if such a field were invalid it would be
  // skipped below while still suppressing the computed length, leaving a
  // close-delimited body on a keep-alive connection; if it were valid but wrong
  // (`Transfer-Encoding: chunked` on fixed bytes) it would mis-frame the body.
  self.headers.each(fn(name, value) {
    if !valid_field_name(name) || !valid_field_value(value) {
      // Skip the field rather than emit a malformed message. The handler's bug
      // should not become a protocol corruption.
      return
    }
    if is_framing_field(name) {
      return
    }
    buf.write_string_utf8(name)
    buf.write_string_utf8(": ")
    buf.write_string_utf8(value)
    buf.write_string_utf8("\r\n")
  })
  let mut extra_streamed = false
  // A driver that knows the body length puts `Content-Length` in `extra`.
  // The derived length below is for a body that is already in memory, so a
  // stream would otherwise be framed twice: `Content-Length: 5` from the
  // driver next to `Content-Length: 0` from the empty in-memory body.
  let mut extra_has_length = false
  for pair in extra {
    let (name, value) = pair
    if !valid_field_name(name) || !valid_field_value(value) {
      continue
    }
    if ascii_eq_ignore_case(name, "Transfer-Encoding") {
      extra_streamed = true
    }
    if ascii_eq_ignore_case(name, "Content-Length") {
      extra_has_length = true
    }
    buf.write_string_utf8(name)
    buf.write_string_utf8(": ")
    buf.write_string_utf8(value)
    buf.write_string_utf8("\r\n")
  }
  // RFC 9110 §6.6.1: an origin server MUST send `Date` on every response for
  // which it has a clock. A cache and a client both use it (age calculation,
  // clock skew), so its absence is a protocol defect, not a style choice. A
  // handler that supplied its own `Date` wins; this only fills the gap.
  // `date_header` owns the status rule; it is shared with the h2/h3 drivers.
  match date_header(self.status.code) {
    Some(date) =>
      if !self.headers.contains("Date") {
        buf.write_string_utf8("Date: ")
        buf.write_string_utf8(date)
        buf.write_string_utf8("\r\n")
      }
    None => ()
  }
  // A bodyless status must not claim a length. RFC 9110 §8.6 forbids a
  // Content-Length on 1xx/204, and 304 has no content whose length could be
  // advertised. `Status::allows_body` is the single source of that rule.
  match self.content_length() {
    Some(len) =>
      if derive_length &&
        self.status.allows_body() &&
        !extra_streamed &&
        !extra_has_length {
        // Both forms must never be sent together (RFC 9112 §6.1). A streamed
        // body carries `Transfer-Encoding` in `extra`, which the old check on
        // `self.headers` could not see, so it also wrote `Content-Length: 0`.
        // A driver-supplied length is the same case: the driver already
        // declared the real length, so the derived one is dropped.
        buf.write_string_utf8("Content-Length: ")
        buf.write_string_utf8(len.to_string())
        buf.write_string_utf8("\r\n")
      }
    None => ()
  }
  buf.write_string_utf8("\r\n")
}

///|
/// Whether a header names framing the serializer owns.
fn is_framing_field(name : StringView) -> Bool {
  ascii_eq_ignore_case(name, "Content-Length") ||
  ascii_eq_ignore_case(name, "Transfer-Encoding")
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
