///|
/// A framework-level request: the parsed head, the captured route parameters,
/// and accessors that raise a typed `HttpError` when extraction fails.
pub struct Request {
  priv matched_route_pattern : String?
  priv wire_protocol : WireProtocol
  priv request_trailer_fields : Array[(String, String)]?
  // The active Service error boundary's representation annotation. Request
  // copies inside that boundary share its ref; each nested or concurrent
  // Service::call_or_error gets a new ref. A standalone Request has none.
  priv representation_error : @ref.Ref[Error?]?
  /// The wire-level request from `shanhai/http`.
  inner : @http.Request
  /// Route parameters captured by the matched pattern.
  params : Array[(String, String)]
  /// Request-scoped extensions populated by middleware.
  extensions : @util.Extensions
  /// A streamed body, when the server chose not to buffer it. `None` means the
  /// bytes are already in `inner.body()`.
  payload : Payload?
  /// Effective JSON decoding cap attached by the matched route, in bytes.
  /// `None` uses `default_json_limit` when JSON is decoded directly.
  json_limit : Int64?
  /// The path in canonical form, computed once from `inner.path()`.
  ///
  /// Routing, guards, middleware, and `path()` all read this value, so two
  /// percent-encoded spellings of one resource cannot select different routes.
  /// `None` marks a target that cannot be canonicalized (a malformed escape, a
  /// dot segment); it is a client error, not a 404.
  canonical_path : CanonicalPath
}

///|
/// The transport protocol observed by the serving driver, not a forwarded
/// scheme, proxy assertion, or authentication signal.
#derive(Eq, Debug)
pub(all) enum WireProtocol {
  Http10
  Http11
  Http2
  Http3
}

///|
pub fn WireProtocol::text(self : WireProtocol) -> String {
  match self {
    Http10 => "HTTP/1.0"
    Http11 => "HTTP/1.1"
    Http2 => "HTTP/2"
    Http3 => "HTTP/3"
  }
}

///|
/// The result of canonicalizing a request target.
///
/// The constructors are not named `Ok`/`Bad` because `Ok` would shadow
/// `Result::Ok` for every module that imports `web`.
pub(all) enum CanonicalPath {
  /// A canonical path, ready to match.
  Canonical(String)
  /// The target is malformed and must be answered with 400.
  Malformed
}

///|
/// Build a request from a parsed head and its route captures.
pub fn Request::new(
  inner : @http.Request,
  params : Array[(String, String)],
) -> Request {
  {
    inner,
    params,
    extensions: @util.Extensions::new(),
    payload: None,
    request_trailer_fields: None,
    representation_error: None,
    json_limit: None,
    canonical_path: canonicalize_path(inner.path()),
    matched_route_pattern: None,
    wire_protocol: match inner.version() {
      @http.Http10 => Http10
      @http.Http11 => Http11
    },
  }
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
/// Replace the body with buffered bytes and clear any stream, keeping the
/// canonical path, route captures and request-scoped extensions. Drivers
/// use this after routing a request by its head.
pub fn Request::with_body(self : Request, body : Bytes) -> Request {
  { ..self, inner: self.inner.with_body(body), payload: None, }
}

///|
/// Attach a streamed body. The server calls this instead of buffering.
pub fn Request::with_payload(self : Request, payload : Payload) -> Request {
  { ..self, payload: Some(payload), request_trailer_fields: None, }
}

///|
/// Attach the effective JSON decoding cap for the matched route.
fn Request::with_json_limit(self : Request, limit : Int64) -> Request {
  { ..self, json_limit: Some(limit), }
}

///|
/// The effective JSON decoding cap attached to this request, if a route
/// supplied one. `None` means the standalone 2 MiB default applies.
pub fn Request::json_limit(self : Request) -> Int64? {
  self.json_limit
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
/// The request path in canonical form (no query).
///
/// This is what routing, guards, and middleware see. For a malformed target it
/// is the raw path, so a logger that runs before routing still prints
/// something; the router answers 400 from `canonical_path_result`.
pub fn Request::path(self : Request) -> String {
  match self.canonical_path {
    Canonical(path) => path
    Malformed => self.inner.path()
  }
}

///|
/// The canonicalization outcome, for the router.
pub fn Request::canonical_path_result(self : Request) -> CanonicalPath {
  self.canonical_path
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
///
/// A malformed query (`?a=%ZZ`) is the client's mistake, so it becomes a 400
/// rather than propagating the codec's `UriError`, which the service boundary
/// would turn into a 500.
pub fn Request::query(self : Request) -> @http.Query raise {
  let raw = self.inner.query_string().unwrap_or("")
  @http.Query::parse(raw) catch {
    @http.UriError::BadEscape(_) =>
      raise HttpError::BadRequest("malformed percent escape in query")
    @http.UriError::BadUtf8 =>
      raise HttpError::BadRequest("query is not valid UTF-8")
  }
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
/// The version of the underlying HTTP/1 message representation. For actual
/// arrival protocol, including HTTP/2 and HTTP/3, use `wire_protocol()`.
pub fn Request::version(self : Request) -> @http.Version {
  self.inner.version()
}

///|
/// The actual protocol observed by the serving driver. This is connection
/// metadata, not the protocol of any prior proxy hop.
pub fn Request::wire_protocol(self : Request) -> WireProtocol {
  self.wire_protocol
}

///|
/// Attach protocol metadata when a driver builds a framework request over
/// its HTTP/1-shaped message representation, or in an explicit fixture.
pub fn Request::with_wire_protocol(
  self : Request,
  wire_protocol : WireProtocol,
) -> Request {
  { ..self, wire_protocol, }
}

///|
/// A cookie's value from the request's `Cookie` field, or `None`.
///
/// RFC 6265 §5.4: a recipient that sees the same name twice should use the
/// first occurrence. Both the session and CSRF middlewares follow this; this
/// accessor is the one a handler should use rather than re-parsing the header.
pub fn Request::cookie(self : Request, name : StringView) -> String? {
  match self.header("Cookie") {
    None => None
    Some(header) => {
      let pairs = @http.parse_request(header)
      let mut found : String? = None
      let mut i = 0
      while found is None && i < pairs.length() {
        let (k, v) = pairs[i]
        if k == name.to_owned() {
          found = Some(v)
        }
        i = i + 1
      }
      found
    }
  }
}

///|
/// Replace a request header, keeping the captures, extensions, and payload.
///
/// A middleware that normalizes a field (lower-cases a host, drops a hop-by-hop
/// header) could only rebuild the whole `@http.Request` before, which loses the
/// route params, the extensions another layer already set, and a streamed
/// payload. This edits in place and keeps the rest.
pub fn Request::with_header(
  self : Request,
  name : String,
  value : String,
) -> Request {
  let headers = self.inner.headers().copy()
  headers.set(name, value)
  // `http.Request` carries the parsed path and query alongside the header map,
  // so replacing only the headers needs a rebuild that keeps both. Those fields
  // are derived from the target, which did not change.
  let inner = @http.Request::new(
    verb=self.inner.verb(),
    target=self.inner.target(),
    version=self.inner.version(),
    headers~,
    body=self.inner.body(),
  )
  { ..self, inner, }
}

///|
/// The host this request is addressed to, or `None` when it names no usable
/// host.
///
/// The value is the host identity: ASCII lower case, without the port and
/// without one trailing dot, with the brackets of an IPv6 literal kept. A
/// handler that has to know which virtual host it is serving reads this
/// instead of parsing the `Host` field itself.
pub fn Request::host(self : Request) -> String? {
  self.inner.host()
}

///|
/// A route parameter captured by the matched pattern.
pub fn Request::param(self : Request, name : StringView) -> String? {
  for pair in self.params {
    let (k, v) = pair
    // Compare through the view: `name.to_owned()` allocated a String for every
    // parameter of every lookup, and handlers call this on the request path.
    if k[:] == name {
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
///
/// For a route registered with `streaming=true` the server does not buffer the
/// body: it hands the handler a `Payload` instead, and `inner.body()` is empty.
/// Returning that empty slice silently would make a handler that forgot to use
/// `body_stream()` read every request as a zero-byte body with no error. This
/// raises instead, so the mistake surfaces on the first request rather than as
/// data loss in production.
pub fn Request::body(self : Request) -> Bytes raise {
  match self.payload {
    Some(_) =>
      raise HttpError::BadRequest(
        "route streams its body; use body_stream() instead of body()",
      )
    None => self.inner.body()
  }
}

///|
/// The peer's address as `ip:port`, when the transport can report it.
///
/// A rate limiter, an audit log, or a per-IP policy needs this and it did not
/// exist: the transport trait now exposes `peer_addr`, and the driver stows the
/// value in the request extensions under this key. `None` for a transport that
/// cannot know (a TLS wrapper without a socket, a test pipe).
pub fn Request::peer_addr(self : Request) -> String? {
  self.extensions.get(PEER_ADDR_KEY)
}

///|
/// The extensions key the driver stores the peer address under.
pub const PEER_ADDR_KEY : String = "shanhai.peer-addr"

///|
/// The extensions key a trusted-proxy layer uses for the resolved client
/// address.
pub const CLIENT_ADDR_KEY : String = "shanhai.client-addr"

///|
/// The extensions key a trusted-proxy layer uses for the resolved client
/// protocol when explicitly enabled.
pub const CLIENT_PROTO_KEY : String = "shanhai.client-proto"

///|
/// The extensions key a trusted-proxy layer uses for the resolved client host
/// when explicitly enabled.
pub const CLIENT_HOST_KEY : String = "shanhai.client-host"

///|
/// The effective client address for logging, auditing, or rate limiting.
///
/// This is the address resolved from a trusted forwarding header when an
/// explicit trusted-proxy layer ran and the socket peer was trusted; otherwise
/// it falls back to the raw socket peer (`peer_addr()`). Forwarding headers
/// alone never change this value.
pub fn Request::client_addr(self : Request) -> String? {
  match self.extensions.get(CLIENT_ADDR_KEY) {
    Some(value) => Some(value)
    None => self.peer_addr()
  }
}

///|
/// The client protocol resolved from a trusted forwarding header, when the
/// trusted-proxy layer was configured to trust proto data.
pub fn Request::client_proto(self : Request) -> String? {
  self.extensions.get(CLIENT_PROTO_KEY)
}

///|
/// The normalized client host resolved from a trusted forwarding header, when
/// the trusted-proxy layer was configured to trust host data.
pub fn Request::client_host(self : Request) -> String? {
  self.extensions.get(CLIENT_HOST_KEY)
}

///|
/// Request-scoped extensions (middleware data).
pub fn Request::extensions(self : Request) -> @util.Extensions {
  self.extensions
}

///|
/// Canonicalize a request path (RFC 3986 §6.2.2).
///
/// Every segment is decoded exactly once, and only the unreserved characters
/// are decoded: `ALPHA / DIGIT / "-" / "." / "_" / "~"`. A reserved character
/// keeps its escape (`%2F` stays `%2F`, distinct from a `/` separator), and the
/// remaining escapes are uppercased. Raw non-ASCII UTF-8 is encoded, so the raw
/// and percent-encoded spellings of one path collapse to the same value.
///
/// Returns `Bad` for input that names no single resource: malformed escapes,
/// invalid UTF-8, dot segments (`..` and its escaped spellings), and NUL or
/// control characters. Those are client errors (400), not misses.
pub fn canonicalize_path(path : String) -> CanonicalPath {
  if path.length() == 0 || !path.has_prefix("/") {
    return Malformed
  }
  // Only unreserved characters and structural slashes can skip the
  // per-segment encoder. The compiler stores e.g. /jobs:run as /jobs%3Arun;
  // an unescaped colon here otherwise misses the registered route.
  let mut plain = true
  for c in path {
    match c {
      'a'..<='z' | 'A'..<='Z' | '0'..<='9' | '-' | '.' | '_' | '~' | '/' => ()
      _ => {
        plain = false
        break
      }
    }
  }
  if plain {
    return if has_dot_segment(path) { Malformed } else { Canonical(path) }
  }
  let out = @buffer.Buffer()
  out.write_byte(b'/')
  let bytes = @utf8.encode(path)
  let mut i = 1
  let segment = @buffer.Buffer()
  // `first` rather than `out.length() > 1`: an empty segment (`//`) writes no
  // bytes, so the length test would swallow the separators it stands for.
  let mut first = true
  let finish_segment = fn() -> Bool {
    let text = decode_segment(segment.to_bytes()) catch { _ => return false }
    segment.reset()
    // A dot segment would silently re-point the path at another resource.
    if text == ".." || text == "." {
      return false
    }
    if !first {
      out.write_byte(b'/')
    }
    first = false
    out.write_string_utf8(@percent.encode(text))
    true
  }
  while i <= bytes.length() {
    if i == bytes.length() || bytes[i] == b'/' {
      if !finish_segment() {
        return Malformed
      }
    } else {
      segment.write_byte(bytes[i])
    }
    i = i + 1
  }
  Canonical(@utf8.decode(out.to_bytes()) catch { _ => "" })
}

///|
/// Whether any segment of an already-plain path is `.` or `..`.
fn has_dot_segment(path : String) -> Bool {
  for segment in path[1:].split("/") {
    if segment == "." || segment == ".." {
      return true
    }
  }
  false
}

///|
/// Decode one raw segment: `%XX` once, then validate UTF-8.
///
/// Raises for a malformed escape, invalid UTF-8, a dot segment (checked by the
/// caller after decoding so `%2e%2e` is caught), or a NUL/control character.
fn decode_segment(raw : Bytes) -> String raise {
  let out = @buffer.Buffer()
  let mut i = 0
  let n = raw.length()
  while i < n {
    let byte = raw[i]
    if byte == b'%' {
      if i + 2 >= n {
        raise HttpError::BadRequest("malformed percent escape")
      }
      let hi = hex_digit(raw[i + 1])
      let lo = hex_digit(raw[i + 2])
      let (hi, lo) = match (hi, lo) {
        (Some(hi), Some(lo)) => (hi, lo)
        _ => raise HttpError::BadRequest("malformed percent escape")
      }
      out.write_byte((hi * 16 + lo).to_byte())
      i = i + 3
    } else {
      out.write_byte(byte)
      i = i + 1
    }
  }
  let bytes = out.to_bytes()
  let text = @utf8.decode(bytes) catch {
    _ => raise HttpError::BadRequest("invalid UTF-8 in path")
  }
  // A control character after decoding is header/log/filesystem injection.
  for byte in bytes {
    if byte < 0x20 || byte == 0x7F {
      raise HttpError::BadRequest("control character in path")
    }
  }
  text
}

///|
fn hex_digit(byte : Byte) -> Int32? {
  match byte {
    b'0'..<=b'9' => Some((byte - b'0').to_int())
    b'a'..<=b'f' => Some((byte - b'a').to_int() + 10)
    b'A'..<=b'F' => Some((byte - b'A').to_int() + 10)
    _ => None
  }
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

///|
/// The full registered route pattern selected for this dispatch, including any
/// group prefix and the registration's original spelling. Returns None before
/// dispatch or for responses not backed by a route registration.
pub fn Request::matched_route_pattern(self : Request) -> String? {
  self.matched_route_pattern
}
