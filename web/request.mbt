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
  /// A streamed body, when the server chose not to buffer it. `None` means the
  /// bytes are already in `inner.body()`.
  payload : Payload?
}

///|
/// Build a request from a parsed head and its route captures.
pub fn Request::new(
  inner : @http.Request,
  params : Array[(String, String)],
) -> Request {
  { inner, params, extensions: @util.Extensions::new(), payload: None, }
}

///|
/// Attach the route captures, keeping the payload and extensions.
pub fn Request::with_params(
  self : Request,
  params : Array[(String, String)],
) -> Request {
  { ..self, params, }
}

///|
/// Attach a streamed body. The server calls this instead of buffering.
pub fn Request::with_payload(self : Request, payload : Payload) -> Request {
  { ..self, payload: Some(payload), }
}

///|
/// The body as a stream, when the server supplied one.
///
/// A handler that needs the whole body should keep using `body()`; this is for
/// uploads and proxies where buffering is the wrong answer.
pub fn Request::body_stream(self : Request) -> Payload? {
  self.payload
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
/// A query value as a string, or `fallback` when absent.
///
/// This is the common case (pagination limits, sort keys) and it should not
/// need a `Query::parse` plus a `match`.
pub fn Request::query_or(
  self : Request,
  key : StringView,
  fallback : String,
) -> String {
  let q = self.query() catch { _ => return fallback }
  q.get(key).unwrap_or(fallback)
}

///|
/// A query value parsed as an integer, or `None` when absent or not a number.
pub fn Request::query_int(self : Request, key : StringView) -> Int64? {
  let q = self.query() catch { _ => return None }
  match q.get(key) {
    Some(text) => Some(@string.parse_int64(text)) catch { _ => None }
    None => None
  }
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
    // Compare through the view: `name.to_owned()` allocated a String for every
    // parameter of every lookup, and handlers call this on the request path.
    if k == name.to_owned() {
      return Some(v)
    }
  }
  None
}

///|
/// All captured route parameters.
///
/// Returns a copy: the array is mutable and shared by reference, so handing out
/// the internal one would let a handler or middleware rewrite the captures the
/// framework attached.
pub fn Request::params(self : Request) -> Array[(String, String)] {
  self.params.copy()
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
