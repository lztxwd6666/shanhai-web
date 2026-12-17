///|
/// Errors produced while parsing an HTTP/1.x message head.
#derive(Debug, Eq)
pub(all) suberror ParseError {
  /// The peer sent bytes that cannot be a message.
  Malformed(String)
  /// A line or section exceeded its configured limit.
  TooLarge(String)
  /// The stream ended before the head was complete.
  UnexpectedEof
  /// The protocol version is not supported.
  UnsupportedVersion(String)
}

///|
/// Hard limits applied to a request or response head.
pub struct Limits {
  /// Maximum bytes of the head, including the terminating empty line.
  head : Int32
  /// Maximum number of header fields.
  fields : Int32
  /// Maximum bytes of a single header line.
  line : Int32
}

///|
/// The default limits: 16 KiB head, 100 fields, 8 KiB line.
pub let default_limits : Limits = { head: 16384, fields: 100, line: 8192, }

///|
/// The result of one parse attempt over a byte prefix.
pub(all) enum Parsed {
  /// A complete head was found; the value is the number of bytes consumed
  /// (including the terminating empty line).
  Complete(Request, Int32)
  /// The bytes do not yet contain a complete head; the caller should read more.
  Incomplete
}

///|
/// Parse an HTTP/1.x request head from a buffer prefix.
///
/// This is deliberately a pull parser over a byte slice rather than a state
/// machine over a reader: it lets a server feed arbitrary chunks, and it makes
/// every error path testable with a fixed byte array.
pub fn parse_head(buf : BytesView, limits~ : Limits) -> Parsed raise ParseError {
  parse_head_from(buf, 0, limits~)
}

///|
/// Like `parse_head`, but tells the search where to from_offset.
///
/// `from_offset` is the byte offset in `buf` from which the caller has not yet
/// looked for the terminator. A server that reads a head across several
/// packets uses this so each refill scans only the new bytes plus a three-byte
/// overlap; the parse result is identical to `parse_head(buf)`.
pub fn parse_head_from(
  buf : BytesView,
  from_offset : Int32,
  limits~ : Limits,
) -> Parsed raise ParseError {
  let start = if from_offset > 3 { from_offset - 3 } else { 0 }
  let head_end = match find_head_end(buf[start:]) {
    Some(end) => Some(end + start)
    None => None
  }
  guard head_end is Some(head_len) else {
    guard buf.length() <= limits.head else {
      raise TooLarge("request head exceeds \{limits.head} bytes")
    }
    return Incomplete
  }
  guard head_len <= limits.head else {
    raise TooLarge("request head exceeds \{limits.head} bytes")
  }
  let head = buf[:head_len]
  let (request_line, rest) = split_line(head)
  let (verb, target, version) = parse_request_line(request_line)
  let headers = parse_fields(rest, limits~)
  // RFC 9112 §§3.2 and 3.2.2: validate the actual Host lines before
  // Request::new can replace them with an absolute target's authority.
  let host_count = headers.slots("Host").length()
  guard host_count <= 1 && (version is Http10 || host_count == 1) else {
    raise Malformed("expected a single Host field")
  }
  if target[0] != '/' && absolute_authority(target) is Some(authority) {
    guard strip_userinfo(authority).length() > 0 else {
      raise Malformed("empty target host")
    }
    if headers.get("Host") is Some(raw) && normalize_host(raw) is None {
      raise Malformed("invalid Host field")
    }
  }
  let request = Request::new(verb~, target~, version~, headers~, body=b"")
  // For origin-form this reuses the host identity already computed by
  // Request::new. HTTP/1.0 may omit Host but not supply an invalid value.
  if request.host() is None && request.header("Host") is Some(_) {
    raise Malformed("invalid request host")
  }
  Parsed::Complete(request, head_len)
}

///|
/// The index just past the terminating CRLFCRLF, or `None` when not yet present.
///
/// Uses the SIMD-accelerated substring search: the hand-rolled byte loop was
/// the single most expensive thing in head parsing, rescanning the whole buffer
/// on every refill.
fn find_head_end(buf : BytesView) -> Int32? {
  match buf.find(b"\r\n\r\n") {
    Some(i) => Some(i + 4)
    None => None
  }
}

///|
/// Split one CRLF-terminated line from the front of `buf`.
fn split_line(buf : BytesView) -> (BytesView, BytesView) {
  match buf.find(b"\r\n") {
    Some(i) => (buf[:i], buf[i + 2:])
    None => (buf, buf[buf.length():])
  }
}

///|
fn parse_request_line(
  line : BytesView,
) -> (Method, String, Version) raise ParseError {
  let mut first = -1
  let mut second = -1
  for i in 0..<line.length() {
    if line[i] == b' ' {
      if first < 0 {
        first = i
      } else if second < 0 {
        second = i
      }
    }
  }
  guard first > 0 && second > first + 1 else {
    raise Malformed("bad request line")
  }
  let meth_bytes = line[:first]
  let target_bytes = line[first + 1:second]
  let version_bytes = line[second + 1:]
  if version_bytes.length() == 0 {
    raise Malformed("empty version")
  }
  guard_ascii(version_bytes, "version")
  guard_ascii(meth_bytes, "method")
  guard_ascii(target_bytes, "target")
  // A target is a URI reference: no C0 controls or DEL (RFC 3986 §2). A tab or
  // other control here would flow into routing and logs.
  for b in target_bytes {
    if b < 0x20 || b == 0x7f {
      raise Malformed("control byte in request target")
    }
  }
  // Fast paths over the raw bytes: no `String` is allocated for the version or
  // a registered method. Unknown method tokens fall back to the generic parser,
  // which preserves them as `Extension`.
  let version = match Version::parse_bytes(version_bytes) {
    Some(v) => v
    None => raise UnsupportedVersion(ascii_of(version_bytes))
  }
  let verb = match Method::parse_bytes(meth_bytes) {
    Some(m) => m
    None =>
      match Method::parse(ascii_of(meth_bytes)) {
        Some(m) => m
        None => raise Malformed("bad method")
      }
  }
  (verb, ascii_of(target_bytes), version)
}

///|
fn parse_fields(rest : BytesView, limits~ : Limits) -> Headers raise ParseError {
  let headers = Headers::new()
  let mut rest = rest
  let mut count = 0
  while rest.length() > 0 {
    let (line, tail) = split_line(rest)
    if line.length() == 0 {
      break
    }
    guard count < limits.fields else {
      raise TooLarge("too many header fields")
    }
    guard line.length() <= limits.line else {
      raise TooLarge("header line too long")
    }
    add_field(headers, line)
    count = count + 1
    rest = tail
  }
  headers
}

///|

///|
/// Decode bytes that have already been proven to be ASCII.
fn ascii_of(bytes : BytesView) -> String {
  // `decode_lossy` is the only conversion that is correct on every backend;
  // the unchecked byte→string constructor interprets bytes differently across
  // targets and silently corrupts request lines when used here.
  @utf8.decode_lossy(bytes)
}

///|
/// Fail unless every byte is in the ASCII range.
fn guard_ascii(bytes : BytesView, what : StringView) -> Unit raise ParseError {
  for b in bytes {
    if b > 0x7f {
      raise Malformed("non-ASCII byte in \{what}")
    }
  }
}

///|
fn add_field(headers : Headers, line : BytesView) -> Unit raise ParseError {
  let colon = match line.find(b":") {
    Some(i) => i
    None => raise Malformed("header line without colon")
  }
  guard colon > 0 else { raise Malformed("empty header name") }
  let name_bytes = line[:colon]
  guard_ascii(name_bytes, "header name")
  // Build the name once and reuse it for validation and storage. The old code
  // decoded it twice; header parsing runs for every field of every request.
  let name = ascii_of(name_bytes)
  if !valid_field_name(name) {
    raise Malformed("invalid header name")
  }
  let value_start = colon + 1
  // RFC 9110 §5.5: OWS around the value is not part of it. The whole run is
  // stripped — a tab or a second space must not leak into a token a handler
  // then compares exactly.
  let value = trim_field_ows(@utf8.decode_lossy(line[value_start:]))
  if !valid_field_value(value) {
    raise Malformed("invalid header value")
  }
  headers.add_unchecked(name, value.to_owned())
}

///|
test "parse simple request" {
  let raw = b"GET /hello?x=1 HTTP/1.1\r\nHost: example.com\r\nAccept: */*\r\n\r\n"
  let parsed = parse_head(raw, limits=default_limits)
  match parsed {
    Complete(req, consumed) => {
      assert_eq(req.verb(), Get)
      assert_eq(req.path(), "/hello")
      assert_eq(req.query_string(), Some("x=1"))
      assert_eq(req.version(), Http11)
      assert_eq(req.header("host"), Some("example.com"))
      assert_eq(consumed, raw.length())
    }
    Incomplete => fail("expected complete")
  }
}

///|
test "parse incomplete" {
  let raw = b"GET / HTTP/1.1\r\nHost: ex"
  let parsed = parse_head(raw, limits=default_limits)
  match parsed {
    Incomplete => ()
    Complete(_, _) => fail("expected incomplete")
  }
}

///|
test "parse post with extra bytes" {
  let raw = b"POST /submit HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello"
  match parse_head(raw, limits=default_limits) {
    Complete(req, consumed) => {
      assert_eq(req.verb(), Post)
      assert_eq(consumed, raw.length() - 5)
    }
    Incomplete => fail("expected complete")
  }
}

///|
test "parse rejects bad version" {
  let raw = b"GET / HTTP/2.0\r\n\r\n"
  let result = Ok(parse_head(raw, limits=default_limits)) catch {
    ParseError::UnsupportedVersion(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match result {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "parse rejects header line without colon" {
  let raw = b"GET / HTTP/1.1\r\nBadHeader\r\n\r\n"
  let result = Ok(parse_head(raw, limits=default_limits)) catch {
    ParseError::Malformed(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match result {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "parse enforces field count" {
  let raw = b"GET / HTTP/1.1\r\nA: 1\r\nB: 2\r\nC: 3\r\n\r\n"
  let limits = { head: 16384, fields: 2, line: 8192, }
  let result = Ok(parse_head(raw, limits~)) catch {
    ParseError::TooLarge(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match result {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "parse enforces head size" {
  let raw = b"GET / HTTP/1.1\r\nHost: example.com\r\n\r\n"
  let limits = { head: 10, fields: 100, line: 8192, }
  let result = Ok(parse_head(raw, limits~)) catch {
    ParseError::TooLarge(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match result {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "parse strips obsolete folding value's surrounding OWS" {
  let raw = b"GET / HTTP/1.1\r\nHost: a\r\nX:   spaced\r\n\r\n"
  match parse_head(raw, limits=default_limits) {
    // RFC 9110 §5.5: the leading OWS run is not part of the value.
    Complete(req, _) => assert_eq(req.header("x"), Some("spaced"))
    Incomplete => fail("expected complete")
  }
}

///|
test "control bytes in the target are rejected" {
  let raw = b"GET /a\tb HTTP/1.1\r\nHost: a\r\n\r\n"
  let r = Ok(parse_head(raw, limits=default_limits)) catch { _ => Err(()) }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}
