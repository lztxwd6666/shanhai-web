///|
/// A URL split into the parts a client needs.
///
/// Kept here rather than in `http` because a server never parses an absolute
/// URL: the request line already gives it origin-form. Only a client resolves
/// `https://host:port/path?query`.
#derive(Debug, Eq)
pub(all) struct Url {
  scheme : String
  host : String
  port : Int32
  path : String
  query : String
  /// The authority as it appears in `Host` (`host` or `host:port`).
  authority : String
}

///|
/// Parse an absolute URL with a case-insensitive `http` or `https` scheme,
/// an optional port and query string. The scheme is stored in lowercase and
/// a fragment is dropped.
pub fn Url::parse(text : StringView) -> Url raise ClientError {
  let scheme_end = match text.find("://") {
    Some(i) => i
    None => raise ClientError::BadUrl("missing scheme")
  }
  let raw_scheme = text[:scheme_end]
  let scheme = match canonical_http_scheme(raw_scheme) {
    Some(value) => value
    None =>
      raise ClientError::BadUrl("unsupported scheme: " + raw_scheme.to_owned())
  }
  let rest = text[scheme_end + 3:]
  // The path can be empty. A slash in a query or fragment does not delimit
  // the authority: stop at the first slash, question mark, or hash.
  let mut authority_end = 0
  while authority_end < rest.length() {
    match rest[authority_end] {
      47 | 63 | 35 => break
      _ => authority_end = authority_end + 1
    }
  }
  let authority = rest[:authority_end]
  // An absolute URL may carry `user:pass@`. Credentials in a URL are never sent
  // on the request line, and keeping them would leak into `Host`, the pool key,
  // and any log line that prints the URL, so they are dropped here.
  let host_port = match last_index_of(authority, '@'.to_int().to_uint16()) {
    Some(i) => authority[i + 1:]
    None => authority
  }
  // Split the port off at the last `:`; an IPv6 literal is bracketed, so its
  // colons are inside the brackets and the last colon is still the separator.
  let (host, port) = match last_index_of(host_port, ':'.to_int().to_uint16()) {
    Some(i) =>
      if i > 0 && !host_port.has_suffix("]") {
        let port_text = host_port[i + 1:]
        let maybe_port = @string.parse_int(port_text) catch {
          _ => raise ClientError::BadUrl("bad port")
        }
        (host_port[:i].to_owned(), maybe_port)
      } else {
        (host_port.to_owned(), if scheme == "https" { 443 } else { 80 })
      }
    None => (host_port.to_owned(), if scheme == "https" { 443 } else { 80 })
  }
  // Reject an empty host (for example `http:///path`) instead of connecting to
  // the default port on the calling host.
  if host.length() == 0 {
    raise ClientError::BadUrl("missing host")
  }
  let after = if authority_end < rest.length() {
    rest[authority_end:]
  } else {
    "/"
  }
  // A fragment (`#...`) never reaches a server, so it is stripped before the
  // path and query are split. Sending it on the request line would be invalid.
  let after = match after.find("#") {
    Some(i) => after[:i]
    None => after
  }
  let (path, query) = match after.find("?") {
    Some(i) => (after[:i].to_owned(), after[i + 1:].to_owned())
    None => (after.to_owned(), "")
  }
  let path = if path.length() == 0 { "/" } else { path }
  let default_port = if scheme == "https" { 443 } else { 80 }
  let authority_text = if port == default_port {
    host
  } else {
    host + ":" + port.to_string()
  }
  { scheme, host, port, path, query, authority: authority_text, }
}

///|
/// HTTP URL schemes are ASCII case-insensitive; use one spelling internally.
fn canonical_http_scheme(text : StringView) -> String? {
  if @util.eq_ignore_case(text, "http") {
    Some("http")
  } else if @util.eq_ignore_case(text, "https") {
    Some("https")
  } else {
    None
  }
}

///|
/// The index of the last occurrence of `needle`, or `None`.
fn last_index_of(text : StringView, needle : UInt16) -> Int32? {
  let mut found : Int32? = None
  let mut i = 0
  while i < text.length() {
    if text[i] == needle {
      found = Some(i)
    }
    i = i + 1
  }
  found
}

///|
/// Client errors.
#derive(Debug)
pub(all) suberror ClientError {
  /// The URL could not be parsed.
  BadUrl(String)
  /// The connection failed.
  Connect(String)
  /// The request could not be sent or the response could not be read.
  Io(String)
  /// Too many redirects.
  TooManyRedirects
  /// A redirect pointed at a scheme or host the client will not follow.
  BadRedirect(String)
  /// The request did not complete within `Client::timeout_ms`.
  Timeout
  /// The response body exceeded `Client::max_body_bytes`.
  BodyTooLarge(Int64)
}

///|
/// One request the client can send.
pub(all) struct Request {
  verb : String
  url : String
  headers : Array[(String, String)]
  body : Bytes
}

///|
/// A client request builder.
pub fn Request::new(verb~ : String, url~ : String) -> Request {
  { verb, url, headers: [], body: b"", }
}

///|
pub fn Request::header(
  self : Request,
  name : String,
  value : String,
) -> Request {
  let headers = self.headers.copy()
  headers.push((name, value))
  { ..self, headers, }
}

///|
pub fn Request::body(self : Request, body : BytesView) -> Request {
  { ..self, body: body.to_owned(), }
}

///|
/// The outcome of a request.
pub(all) struct Response {
  status : Int32
  headers : Array[(String, String)]
  body : Bytes
  /// The final URL after redirects.
  url : String
}

///|
pub fn Response::header(self : Response, name : String) -> String? {
  for pair in self.headers {
    let (k, v) = pair
    if @util.eq_ignore_case(k, name) {
      return Some(v)
    }
  }
  None
}

///|
pub fn Response::text(self : Response) -> String {
  @utf8.decode_lossy(self.body)
}

///|
test "parse an http url with a port" {
  let u = Url::parse("http://127.0.0.1:8080/files/a?x=1")
  assert_eq(u.scheme, "http")
  assert_eq(u.host, "127.0.0.1")
  assert_eq(u.port, 8080)
  assert_eq(u.path, "/files/a")
  assert_eq(u.query, "x=1")
  assert_eq(u.authority, "127.0.0.1:8080")
}

///|
test "parse an https url uses the default port" {
  let u = Url::parse("https://example.com/x")
  assert_eq(u.port, 443)
  assert_eq(u.authority, "example.com")
  assert_eq(u.path, "/x")
}

///|
test "a url without a path becomes /" {
  let u = Url::parse("http://example.com")
  assert_eq(u.path, "/")
}

///|
test "a fragment is dropped from the request target" {
  // Fragments never reach a server; a client strips one before sending.
  let u = Url::parse("http://h/p#frag")
  assert_eq(u.path, "/p")
  assert_eq(u.query, "")
}

///|
test "a fragment after a query is dropped" {
  let u = Url::parse("http://h/p?x=1#frag")
  assert_eq(u.path, "/p")
  assert_eq(u.query, "x=1")
}

///|
test "a bad scheme is rejected" {
  let r = try {
    ignore(Url::parse("ftp://h/x"))
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "userinfo is stripped from the authority" {
  let u = Url::parse("http://user:pass@example.com:8080/p")
  assert_eq(u.host, "example.com")
  assert_eq(u.port, 8080)
  assert_eq(u.authority, "example.com:8080")
}

///|
test "a bracketed ipv6 literal keeps its colons" {
  let u = Url::parse("http://[::1]:8080/x")
  assert_eq(u.host, "[::1]")
  assert_eq(u.port, 8080)
  assert_eq(u.authority, "[::1]:8080")
}

///|
test "an empty host is rejected" {
  let r = try {
    ignore(Url::parse("http:///path"))
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(r)
}
