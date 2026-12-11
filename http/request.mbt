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
  /// The host identity, computed once when the request was built.
  host : String?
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
  // RFC 9112 §3.2.2: when the request-target is absolute-form, the server MUST
  // use the target's authority and ignore the received Host field. Trusting
  // Host instead lets a forwarding layer and the origin disagree about the
  // host (host confusion, cache poisoning).
  match absolute_authority(target) {
    Some(authority) => {
      // The userinfo is not part of the host: `http://user:secret@victim/x`
      // names the host `victim`, and the password must not travel past the
      // request line.
      let host = strip_userinfo(authority)
      // The authority is peer input: `set` aborts on an invalid value, and a
      // target carrying a control byte must be a 400, not a process abort.
      if host.length() > 0 && valid_field_value(host) {
        headers.set("Host", host.to_owned())
      }
    }
    None => ()
  }
  let host = match headers.get("Host") {
    Some(value) => normalize_host(value)
    None => None
  }
  { verb, target, version, headers, body, path, query, host, }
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
      let raw_path = absolute[:i]
      // `http://host?x=1` has an empty path; origin-form semantics say `/`.
      let path = if raw_path.length() == 0 { "/" } else { raw_path.to_owned() }
      let query = absolute[i + 1:]
      if query.length() == 0 {
        (path, None)
      } else {
        (path, Some(query.to_owned()))
      }
    }
    None => {
      let path = if absolute.length() == 0 { "/" } else { absolute.to_owned() }
      (path, None)
    }
  }
}

///|
/// The length of a leading `http://` or `https://` scheme prefix, matched
/// case-insensitively, or 0 when the target is not absolute-form.
fn scheme_prefix_len(target : StringView) -> Int32 {
  if target.length() >= 7 && ascii_eq_ignore_case(target[:7], "http://") {
    7
  } else if target.length() >= 8 && ascii_eq_ignore_case(target[:8], "https://") {
    8
  } else {
    0
  }
}

///|
/// The authority of an absolute-form target, or `None` for origin-form.
fn absolute_authority(target : StringView) -> String? {
  let n = scheme_prefix_len(target)
  if n == 0 {
    return None
  }
  let after = target[n:]
  let slash = after.find("/")
  let question = after.find("?")
  let end = match (slash, question) {
    (Some(a), Some(b)) => if a < b { a } else { b }
    (Some(a), None) => a
    (None, Some(b)) => b
    (None, None) => after.length()
  }
  Some(after[:end].to_owned())
}

///|
/// The authority without its userinfo: everything after the last `@`.
///
/// The userinfo of an absolute-form target is not the host. Splitting on the
/// last `@` keeps the host of a target that names the user with an `@`, the
/// way a URL parser does.
fn strip_userinfo(authority : StringView) -> StringView {
  match authority.rev_find("@") {
    Some(i) => authority[i + 1:]
    None => authority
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
  let n = scheme_prefix_len(target)
  if n == 0 {
    return target
  }
  let after = target[n:]
  // The authority runs to the next `/` or `?`; no path means `/`, but a query
  // still has to survive.
  match after.find("/") {
    Some(i) => after[i:]
    None =>
      match after.find("?") {
        Some(i) => after[i:]
        None => "/"
      }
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
/// The host this request is addressed to, or `None` when it names no usable
/// host.
///
/// The value is the host identity: ASCII lower case, without the port and
/// without one trailing dot, with the brackets of an IPv6 literal kept. It is
/// computed once, when the request is built, so it does not follow a later
/// change to the header table.
pub fn Request::host(self : Request) -> String? {
  self.host
}

///|
/// Whether the peer asked to close the connection after this message.
pub fn Request::wants_close(self : Request) -> Bool {
  // `Connection` is a list and may appear more than once; every field's
  // options apply, so one `close` anywhere is decisive (RFC 9110 §5.3).
  let fields = self.headers.get_all("Connection")
  if fields.length() == 0 {
    return !self.version.defaults_keep_alive()
  }
  for v in fields {
    for token in split_list(v) {
      if ascii_eq_ignore_case(token, "close") {
        return true
      }
    }
  }
  false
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
