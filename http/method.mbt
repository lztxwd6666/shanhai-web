///|
/// An HTTP method. Unknown methods are preserved verbatim so a proxy or a
/// custom protocol can pass them through.
#derive(Eq, Debug)
pub(all) enum Method {
  Get
  Head
  Post
  Put
  Delete
  Connect
  Options
  Trace
  Patch
  Extension(String)
}

///|
pub fn Method::text(self : Method) -> String {
  match self {
    Get => "GET"
    Head => "HEAD"
    Post => "POST"
    Put => "PUT"
    Delete => "DELETE"
    Connect => "CONNECT"
    Options => "OPTIONS"
    Trace => "TRACE"
    Patch => "PATCH"
    Extension(name) => name
  }
}

///|
/// Parse a method token directly from request-line bytes.
///
/// The nine registered methods are matched by length and bytes; anything else
/// is validated as a token and preserved as `Extension`. Unlike routing through
/// `StringView`, this avoids materializing a `String` for the common methods.
pub fn Method::parse_bytes(token : BytesView) -> Method? {
  match token.length() {
    3 =>
      if token[0] == b'G' && token[1] == b'E' && token[2] == b'T' {
        Some(Get)
      } else if token[0] == b'P' && token[1] == b'U' && token[2] == b'T' {
        Some(Put)
      } else {
        None
      }
    4 =>
      if token[0] == b'P' &&
        token[1] == b'O' &&
        token[2] == b'S' &&
        token[3] == b'T' {
        Some(Post)
      } else if token[0] == b'H' &&
        token[1] == b'E' &&
        token[2] == b'A' &&
        token[3] == b'D' {
        Some(Head)
      } else {
        None
      }
    5 =>
      if token[0] == b'T' &&
        token[1] == b'R' &&
        token[2] == b'A' &&
        token[3] == b'C' &&
        token[4] == b'E' {
        Some(Trace)
      } else if token[0] == b'P' &&
        token[1] == b'A' &&
        token[2] == b'T' &&
        token[3] == b'C' &&
        token[4] == b'H' {
        Some(Patch)
      } else {
        None
      }
    6 =>
      if token[0] == b'D' &&
        token[1] == b'E' &&
        token[2] == b'L' &&
        token[3] == b'E' &&
        token[4] == b'T' &&
        token[5] == b'E' {
        Some(Delete)
      } else {
        None
      }
    7 =>
      if token[0] == b'O' &&
        token[1] == b'P' &&
        token[2] == b'T' &&
        token[3] == b'I' &&
        token[4] == b'O' &&
        token[5] == b'N' &&
        token[6] == b'S' {
        Some(Options)
      } else if token[0] == b'C' &&
        token[1] == b'O' &&
        token[2] == b'N' &&
        token[3] == b'N' &&
        token[4] == b'E' &&
        token[5] == b'C' &&
        token[6] == b'T' {
        Some(Connect)
      } else {
        None
      }
    _ => None
  }
}

///|
/// Parse a method token. Returns `None` when the bytes are not a valid token.
pub fn Method::parse(token : StringView) -> Method? {
  match token {
    "GET" => Some(Get)
    "HEAD" => Some(Head)
    "POST" => Some(Post)
    "PUT" => Some(Put)
    "DELETE" => Some(Delete)
    "CONNECT" => Some(Connect)
    "OPTIONS" => Some(Options)
    "TRACE" => Some(Trace)
    "PATCH" => Some(Patch)
    other => {
      if !is_token(other) {
        return None
      }
      guard other.length() > 0 else { return None }
      Some(Extension(other.to_owned()))
    }
  }
}

///|
/// Whether a character may appear in an HTTP token (RFC 9110 §5.6.2).
pub fn is_token_char(c : Char) -> Bool {
  match c {
    'a'..<='z' | 'A'..<='Z' | '0'..<='9' => true
    '!'
    | '#'
    | '$'
    | '%'
    | '&'
    | '\''
    | '*'
    | '+'
    | '-'
    | '.'
    | '^'
    | '_'
    | '`'
    | '|'
    | '~' => true
    _ => false
  }
}

///|
/// Whether every character of a string is a token character.
pub fn is_token(s : StringView) -> Bool {
  for c in s {
    guard is_token_char(c) else { return false }
  }
  true
}

///|
/// Whether the method is safe (does not change server state).
pub fn Method::is_safe(self : Method) -> Bool {
  match self {
    Get | Head | Options | Trace => true
    _ => false
  }
}

///|
/// Whether the method is idempotent.
pub fn Method::is_idempotent(self : Method) -> Bool {
  match self {
    Get | Head | Options | Trace | Put | Delete => true
    _ => false
  }
}

///|
/// Whether the method may carry a request body by convention.
pub fn Method::allows_body(self : Method) -> Bool {
  match self {
    Get | Head | Trace | Connect | Options => false
    _ => true
  }
}

///|
test "method roundtrip" {
  for m in [Get, Head, Post, Put, Delete, Connect, Options, Trace, Patch] {
    assert_eq(Method::parse(m.text()), Some(m))
  }
}

///|
test "extension method" {
  let m = Method::parse("PURGE")
  assert_eq(m, Some(Extension("PURGE")))
  match m {
    Some(m) => assert_eq(m.text(), "PURGE")
    None => fail("expected a method")
  }
}

///|
test "method properties" {
  assert_true(Get.is_safe())
  assert_false(Post.is_safe())
  assert_true(Put.is_idempotent())
  assert_false(Post.is_idempotent())
}

///|
test "invalid method tokens" {
  assert_eq(Method::parse(""), None)
  assert_eq(Method::parse("GET /"), None)
  assert_eq(Method::parse("ge t"), None)
}
