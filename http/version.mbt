///|
/// The HTTP protocol version of a message.
#derive(Eq, Debug)
pub(all) enum Version {
  Http10
  Http11
}

///|
pub fn Version::text(self : Version) -> String {
  match self {
    Http10 => "HTTP/1.0"
    Http11 => "HTTP/1.1"
  }
}

///|
/// Parse a version token exactly as it appears on the request line.
pub fn Version::parse(token : StringView) -> Version? {
  match token {
    "HTTP/1.1" => Some(Http11)
    "HTTP/1.0" => Some(Http10)
    _ => None
  }
}

///|
/// Parse the version token from raw request-line bytes without allocating.
///
/// The request line is proven ASCII by the caller, so the eight bytes are
/// compared directly against the two supported spellings. This keeps the hot
/// path free of the `String` the generic parser would build.
pub fn Version::parse_bytes(token : BytesView) -> Version? {
  if token.length() != 8 {
    return None
  }
  // `HTTP/1.` then a final digit.
  if token[0] != b'H' ||
    token[1] != b'T' ||
    token[2] != b'T' ||
    token[3] != b'P' ||
    token[4] != b'/' ||
    token[5] != b'1' ||
    token[6] != b'.' {
    return None
  }
  match token[7] {
    b'1' => Some(Http11)
    b'0' => Some(Http10)
    _ => None
  }
}

///|
/// HTTP/1.1 defaults to persistent connections; HTTP/1.0 does not.
pub fn Version::defaults_keep_alive(self : Version) -> Bool {
  match self {
    Http11 => true
    Http10 => false
  }
}

///|
test "version" {
  assert_eq(Version::parse("HTTP/1.1"), Some(Http11))
  assert_eq(Version::parse("HTTP/2"), None)
  assert_true(Http11.defaults_keep_alive())
  assert_false(Http10.defaults_keep_alive())
}
