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
