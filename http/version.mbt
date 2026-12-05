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
