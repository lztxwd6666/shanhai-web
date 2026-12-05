///|
/// A framework-level request: the parsed head, the captured route parameters,
/// and accessors that raise a typed `HttpError` when extraction fails.
pub struct Request {
  /// The wire-level request from `shanhai/http`.
  inner : @http.Request
  /// Route parameters captured by the matched pattern.
  params : Array[(String, String)]
  /// Request-scoped extensions populated by middleware.
  extensions : @util.Extensions
}

///|
/// Build a request from a parsed head and its route captures.
pub fn Request::new(
  inner : @http.Request,
  params : Array[(String, String)],
) -> Request {
  { inner, params, extensions: @util.Extensions::new(), }
}

///|
pub fn Request::inner(self : Request) -> @http.Request {
  self.inner
}

///|
/// The request path (no query).
pub fn Request::path(self : Request) -> String {
  self.inner.path()
}

///|
/// The HTTP method.
pub fn Request::verb(self : Request) -> @http.Method {
  self.inner.verb()
}

///|
/// The raw query string, if any.
pub fn Request::query_string(self : Request) -> String? {
  self.inner.query_string()
}

///|
/// Parse the query string into a decoded `Query`.
pub fn Request::query(self : Request) -> @http.Query raise {
  let raw = self.inner.query_string().unwrap_or("")
  @http.Query::parse(raw)
}

///|
/// The first value for a header, case-insensitively.
pub fn Request::header(self : Request, name : StringView) -> String? {
  self.inner.header(name)
}

///|
/// A route parameter captured by the matched pattern.
pub fn Request::param(self : Request, name : StringView) -> String? {
  for pair in self.params {
    let (k, v) = pair
    if k == name.to_owned() {
      return Some(v)
    }
  }
  None
}

///|
/// All captured route parameters.
pub fn Request::params(self : Request) -> Array[(String, String)] {
  self.params
}

///|
/// The raw request body.
pub fn Request::body(self : Request) -> Bytes {
  self.inner.body()
}

///|
/// Request-scoped extensions (middleware data).
pub fn Request::extensions(self : Request) -> @util.Extensions {
  self.extensions
}

///|
test "request param lookup" {
  let h = @http.Headers::new()
  h.add("Host", "x")
  let inner = @http.Request::new(
    verb=Get,
    target="/u/42",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [("id", "42")])
  assert_eq(req.param("id"), Some("42"))
  assert_eq(req.param("missing"), None)
  assert_eq(req.path(), "/u/42")
  assert_eq(req.verb(), Get)
}
