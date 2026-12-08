///|
/// A parsed HTTP request head together with its body reader.
///
/// The body is a `Bytes` copy capped by the server's configured limit; streaming
/// bodies are exposed by the server layer, which hands out the connection reader
/// before the body is buffered.
pub struct Request {
  verb : Method
  target : String
  version : Version
  headers : Headers
  body : Bytes
  path : String
  query : String?
}

///|
pub fn Request::new(
  verb~ : Method,
  target~ : String,
  version~ : Version,
  headers~ : Headers,
  body~ : Bytes,
) -> Request {
  let (path, query) = split_target(target)
  { verb, target, version, headers, body, path, query, }
}

///|
/// Split a request target into path and query, dropping any fragment.
pub fn split_target(target : StringView) -> (String, String?) {
  let no_frag = match target.find("#") {
    Some(i) => target[:i]
    None => target
  }
  // Absolute-form (`GET http://host/path HTTP/1.1`): a proxy and some clients
  // send it. The authority is not part of the route path, so it is dropped;
  // `Host` then comes from the request head as usual.
  let absolute = strip_absolute_form(no_frag)
  match absolute.find("?") {
    Some(i) => {
      let path = absolute[:i].to_owned()
      let query = absolute[i + 1:]
      if query.length() == 0 {
        (path, None)
      } else {
        (path, Some(query.to_owned()))
      }
    }
    None => (absolute.to_owned(), None)
  }
}

///|
/// Drop `scheme://authority` from an absolute-form target.
///
/// Returns the target unchanged when it is already origin-form (`/path`), and
/// returns `/` for `*` (asterisk-form), which only `OPTIONS` may use. CONNECT's
/// authority-form (`host:port`) is left as-is; the server handles it before
/// routing.
fn strip_absolute_form(target : StringView) -> StringView {
  if target.length() == 0 {
    return target
  }
  if target == "*" {
    return "/"
  }
  if !(target.has_prefix("http://") ||
    target.has_prefix("https://") ||
    target.has_prefix("HTTP://") ||
    target.has_prefix("HTTPS://")) {
    return target
  }
  let scheme_end = match target.find("://") {
    Some(i) => i
    None => return target
  }
  let after = target[scheme_end + 3:]
  // The authority runs to the next `/`; no `/` means the path is `/`.
  match after.find("/") {
    Some(i) => after[i:]
    None => "/"
  }
}

///|
pub fn Request::verb(self : Request) -> Method {
  self.verb
}

///|
pub fn Request::path(self : Request) -> String {
  self.path
}

///|
/// The raw request-target exactly as it appeared on the request line.
///
/// `path()` is the origin-form path after absolute-form stripping; this is the
/// original text, which the driver needs to tell absolute-form from origin-form
/// (RFC 9112 §3.2 accepts absolute-form in place of a Host field).
pub fn Request::target(self : Request) -> String {
  self.target
}

///|
pub fn Request::query_string(self : Request) -> String? {
  self.query
}

///|
pub fn Request::headers(self : Request) -> Headers {
  self.headers
}

///|
pub fn Request::body(self : Request) -> Bytes {
  self.body
}

///|
pub fn Request::version(self : Request) -> Version {
  self.version
}

///|
pub fn Request::header(self : Request, name : StringView) -> String? {
  self.headers.get(name)
}

///|
/// Whether the peer asked to close the connection after this message.
pub fn Request::wants_close(self : Request) -> Bool {
  match self.headers.get("Connection") {
    Some(v) => {
      let mut close = false
      for token in split_list(v) {
        if ascii_eq_ignore_case(token, "close") {
          close = true
        }
      }
      close
    }
    None => !self.version.defaults_keep_alive()
  }
}

///|
test "target split" {
  assert_eq(split_target("/a/b"), ("/a/b", None))
  assert_eq(split_target("/a?x=1"), ("/a", Some("x=1")))
  assert_eq(split_target("/a?x=1&y=2"), ("/a", Some("x=1&y=2")))
  assert_eq(split_target("/a?"), ("/a", None))
  assert_eq(split_target("/a#frag"), ("/a", None))
}

///|
test "request accessors" {
  let h = Headers::new()
  h.add("Host", "example.com")
  let r = Request::new(
    verb=Get,
    target="/hello?q=1",
    version=Http11,
    headers=h,
    body=b"",
  )
  assert_eq(r.path(), "/hello")
  assert_eq(r.query_string(), Some("q=1"))
  assert_eq(r.header("host"), Some("example.com"))
  assert_false(r.wants_close())
}

///|
test "connection close" {
  let h = Headers::new()
  h.add("Connection", "keep-alive, close")
  let r = Request::new(
    verb=Get,
    target="/",
    version=Http10,
    headers=h,
    body=b"",
  )
  assert_true(r.wants_close())
  let r10 = Request::new(
    verb=Get,
    target="/",
    version=Http10,
    headers=Headers::new(),
    body=b"",
  )
  assert_true(r10.wants_close())
  let r11 = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=Headers::new(),
    body=b"",
  )
  assert_false(r11.wants_close())
}

///|
/// Return a copy of the request with a body attached. Used by the server after
/// it has read and buffered the body according to the request's framing.
pub fn Request::with_body(self : Request, body : Bytes) -> Request {
  { ..self, body, }
}
