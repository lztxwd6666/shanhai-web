///|
/// An HTTP client with connection reuse, redirects, and cookies.
///
/// The transport is the standard library's `ClientConnection`; this package
/// adds the three things a service needs that a one-shot request does not:
///
/// 1. **Pooling.** A connection kept alive by the server is returned to an
///    idle list keyed by origin and reused, so a loop of requests to one host
///    does not pay a TCP (and TLS) handshake each time.
/// 2. **Redirects.** `301`/`302`/`303`/`307`/`308` are followed a bounded
///    number of times, with the method rewritten per RFC 9110 §15.4.
/// 3. **Cookies.** `Set-Cookie` values are stored per host and sent back.
///
/// Sends are direct unless configured for a proxy. Eligible direct HTTPS
/// requests negotiate HTTP/2 or HTTP/1.1.
/// Direct stale-connection retries are limited to idempotent methods.
/// The verified HTTPS HTTP/2 methods are separate opt-ins.
pub struct Client {
  /// Idle connections keyed by origin.
  idle : Map[String, Array[@net.ClientConnection]]
  priv connect_proxy : HttpForwardProxy?
  priv forward_proxy : HttpForwardProxy?
  priv proxy_auth : String?
  priv h2_trust : Ref[Bool]
  priv h2_epoch : Ref[Ref[Bool]]
  priv h2_idle : Map[String, (Ref[Bool], Int64, HttpsClientLease)]
  priv negotiated_idle : Map[(String, String), Array[HttpsClientLease]]
  priv h2_mux : Map[String, H2MuxPoolEntry]
  priv h2_mux_admissions : Map[String, H2MuxAdmission]
  priv scoped_cookies : ScopedCookieJar?
  /// The most idle connections kept per origin.
  max_idle_per_host : Int32
  /// Cookies keyed by host name.
  cookies : Map[String, Array[String]]
  /// The cookie names, per host, that were set with `Secure`. They are withheld
  /// from an `http` request, so a downgrade redirect cannot leak them in
  /// cleartext.
  secure_cookies : Map[String, Map[String, Bool]]
  /// How many redirects to follow.
  max_redirects : Int32
  /// Per-attempt deadline for connect + send + read, in milliseconds.
  timeout_ms : Int32
  /// The largest response body accepted, in bytes.
  max_body_bytes : Int64
  /// How an `https` peer certificate is checked. `SystemRoot` by default;
  /// `NoVerification` must be opted into explicitly.
  tls_trust : @tls.TrustedRoot
}

///|
pub fn Client::new() -> Client {
  {
    idle: Map([]),
    connect_proxy: None,
    forward_proxy: None,
    proxy_auth: None,
    h2_trust: Ref(false),
    h2_epoch: Ref(Ref(false)),
    h2_idle: Map([]),
    negotiated_idle: Map([]),
    h2_mux: Map([]),
    h2_mux_admissions: Map([]),
    scoped_cookies: None,
    max_idle_per_host: 4,
    cookies: Map([]),
    secure_cookies: Map([]),
    max_redirects: 5,
    timeout_ms: 30_000,
    max_body_bytes: 16L * 1024L * 1024L,
    tls_trust: @tls.SystemRoot,
  }
}

///|
/// Configure unauthenticated HTTP CONNECT for eligible verified HTTPS requests.
/// Unsupported requests and cross-origin redirects fail without going direct.
/// A tunnel is owned by one exchange and is not pooled. Replaces any
/// plain HTTP forward-proxy configuration.
pub fn Client::https_connect_proxy(
  self : Client,
  proxy : HttpForwardProxy,
) -> Client {
  { ..self, connect_proxy: Some(proxy), forward_proxy: None, }
}

///|
/// Configure HTTP Basic credentials for the selected CONNECT or plain HTTP
/// forwarding proxy. The encoded Authorization value is sent only to that
/// proxy (never to the origin and never logged), and a proxy 407 is reported
/// as a diagnostic Connect error rather than a silent direct fallback.
pub fn Client::proxy_auth(
  self : Client,
  username : String,
  password : String,
) -> Client raise ClientError {
  let valid_text = fn(text : String) -> Bool {
    text.iter().all(c => c.to_int() >= 0x20 && c.to_int() != 0x7f)
  }
  guard valid_text(username) && valid_text(password) && !username.contains(":") else {
    raise ClientError::BadUrl(
      "proxy credentials must not contain control characters or a colon in the username",
    )
  }
  let encoded = @base64.encode(
    @utf8.encode(username + ":" + password),
    padding=true,
  )
  { ..self, proxy_auth: Some("Basic " + encoded), }
}

///|
/// Configure a trusted plain HTTP forward proxy for GET/HEAD sent with
/// `send`, without caller headers or a body. Replaces CONNECT configuration.
/// Only same-origin redirects are followed, with a fresh connection per hop.
/// The scoped cookie jar and proxy auth are opt-in. No retry, pool or fallback.
pub fn Client::http_forward_proxy(
  self : Client,
  proxy : HttpForwardProxy,
) -> Client {
  { ..self, connect_proxy: None, forward_proxy: Some(proxy), }
}

///|
/// Set the per-attempt deadline in milliseconds.
pub fn Client::timeout_ms(self : Client, ms : Int32) -> Client {
  { ..self, timeout_ms: ms, }
}

///|
/// Set the largest response body accepted.
pub fn Client::max_body_bytes(self : Client, n : Int64) -> Client {
  { ..self, max_body_bytes: n, }
}

///|
/// Turn off `https` peer-certificate verification.
///
/// This is never the default: a client that silently accepts any certificate
/// cannot detect an interception. Use it only for a pinned test endpoint, and
/// prefer `Client::tls_root` with a private root whenever one exists.
pub fn Client::tls_no_verify(self : Client) -> Client {
  { ..self, tls_trust: @tls.NoVerification, h2_trust: Ref(false), }
}

///|
/// Trust only the certificates in `pem_file` as the root, for an `https` peer
/// whose certificate is issued by a private or self-signed authority.
pub fn Client::tls_root(self : Client, pem_file : String) -> Client {
  { ..self, tls_trust: @tls.CustomPemFile(pem_file), h2_trust: Ref(false), }
}

///|
/// Whether a method may be retried without risking a duplicate side effect.
///
/// The rule lives on `@http.Method`; an unknown verb (a `PROPFIND` off a
/// string) is not idempotent, which matches the previous string list.
fn is_idempotent(verb : String) -> Bool {
  match @http.Method::parse(verb) {
    Some(parsed) => parsed.is_idempotent()
    None => false
  }
}

///|
test "only idempotent methods are retried" {
  for verb in ["GET", "HEAD", "PUT", "DELETE", "OPTIONS", "TRACE"] {
    assert_true(is_idempotent(verb))
  }
  for verb in ["POST", "PATCH"] {
    assert_false(is_idempotent(verb))
  }
}

///|
test "tls verification is on unless explicitly disabled" {
  let client = Client::new()
  assert_true(client.tls_trust is @tls.SystemRoot)
  assert_true(client.tls_no_verify().tls_trust is @tls.NoVerification)
  assert_true(
    client.tls_root("/tmp/root.pem").tls_trust is @tls.CustomPemFile(_),
  )
}

///|
test "a secure cookie is retained but withheld from http" {
  let client = Client::new()
  client.store_cookie("example.com", "session=abc; Path=/; Secure")
  assert_true(client.cookie_header("example.com", "https") is Some(_))
  assert_true(client.cookie_header("example.com", "http") is None)
  // A non-secure cookie is sent over both schemes.
  client.store_cookie("example.com", "pref=dark; Path=/")
  let plain = client.cookie_header("example.com", "http")
  match plain {
    Some(v) => assert_false(v.contains("session=abc"))
    None => fail("expected the non-secure cookie")
  }
}

///|
/// An origin key for the pool: scheme + authority.
fn origin_of(url : Url) -> String {
  url.scheme + "://" + url.authority
}

///|
/// Send a request, following redirects, and return the final response.
pub async fn Client::send(
  self : Client,
  request : Request,
) -> Response raise ClientError {
  let mut current = request
  let mut url = Url::parse(current.url)
  let mut hops = 0
  for ;; {
    let (response, negotiated) = self.send_once(current, url, url.to_string())
    let status = response.status
    let location = match response.header("location") {
      Some(v) => v
      None => ""
    }
    let redirect = status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308
    if !redirect || location.length() == 0 {
      return response
    }
    if hops >= self.max_redirects {
      raise ClientError::TooManyRedirects
    }
    hops = hops + 1
    // A redirect may only target `http` or `https`. A reference with any other
    // explicit scheme is refused rather than resolved as a relative path, which
    // would silently turn `mailto:x` into a request for `mailto:x` on this host.
    match reference_scheme(location) {
      Some(scheme) =>
        if !@util.eq_ignore_case(scheme, "http") &&
          !@util.eq_ignore_case(scheme, "https") {
          raise ClientError::BadRedirect(
            "cannot follow " + scheme + ": redirect",
          )
        }
      None => ()
    }
    let next_url = resolve_redirect(url, location)
    let next = Url::parse(next_url)
    if self.connect_proxy is Some(_) && !same_origin(url, next) {
      raise ClientError::BadRedirect(
        "configured HTTPS CONNECT does not follow cross-origin redirects",
      )
    }
    if self.forward_proxy is Some(_) {
      check_forward_redirect(same_origin(url, next), current.verb, status)
    }
    // RFC 9110 §15.4: 303 always becomes GET; 301/302 become GET for a
    // non-GET (historic browser behavior, now specified); 307/308 preserve.
    let (verb, body) = if status == 303 {
      ("GET", b"")
    } else if (status == 301 || status == 302) &&
      current.verb != "GET" &&
      current.verb != "HEAD" {
      ("GET", b"")
    } else {
      (current.verb, current.body)
    }
    let conditional = negotiated && conditional_https_write(current)
    let scoped_headers = conditional_write_redirect_headers(
      current.headers,
      conditional,
      verb,
    )
    // A redirect that leaves the origin must not carry credentials to the new
    // host: `Authorization` is scoped to the origin it was minted for, and a
    // cookie jar keyed by host would not have attached its cookies anyway.
    let headers = if same_origin(url, next) {
      scoped_headers
    } else {
      without_credentials(
        scoped_headers,
        drop_request_id=negotiated,
        drop_traceparent=negotiated,
      )
    }
    let headers = if verb != current.verb ||
      (!current.body.is_empty() && body.is_empty()) {
      without_redirect_body_headers(headers)
    } else {
      headers
    }
    current = { verb, url: next_url, headers, body, }
    url = next
  }
}

///|
fn conditional_write_redirect_headers(
  headers : Array[(String, String)],
  negotiated_conditional : Bool,
  next_verb : String,
) -> Array[(String, String)] raise ClientError {
  if !negotiated_conditional {
    return headers
  }
  guard next_verb == "GET" else {
    raise BadRedirect(
      "negotiated conditional HTTPS writes do not replay across redirects",
    )
  }
  headers.filter(pair => !@util.eq_ignore_case(pair.0, "if-match"))
}

///|
/// A trusted forward proxy does not gain authority to replay a buffered POST.
fn check_forward_redirect(
  same : Bool,
  verb : String,
  status : Int32,
) -> Unit raise ClientError {
  guard same else {
    raise ClientError::BadRedirect(
      "configured HTTP forwarding does not follow cross-origin redirects",
    )
  }
  if verb == "POST" && (status == 307 || status == 308) {
    raise ClientError::BadRedirect(
      "configured HTTP forwarding does not replay buffered POST bodies",
    )
  }
}

///|
/// A fragment is client-side only, and cannot influence the HTTP target.
fn fragmentless_reference(location : StringView) -> StringView {
  match location.find("#") {
    Some(i) => location[:i]
    None => location
  }
}

///|
/// The explicit scheme of a `Location` reference, or `None` for a relative one.
///
/// A scheme is `ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )` followed by `:`
/// (RFC 3986 §3.1), and `//host` is a network-path reference, not a scheme.
fn reference_scheme(location : StringView) -> String? {
  let location = fragmentless_reference(location)
  if location.has_prefix("//") {
    return None
  }
  let colon = match location.find(":") {
    Some(i) => i
    None => return None
  }
  let prefix = location[:colon]
  // Once the query begins, a colon belongs to its data, not a scheme.
  if prefix.is_empty() || prefix.contains("/") || prefix.contains("?") {
    return None
  }
  Some(prefix.to_owned())
}

///|
/// Whether two URLs share scheme, host, and port (RFC 6454 "same origin").
fn same_origin(a : Url, b : Url) -> Bool {
  a.scheme == b.scheme && a.host == b.host && a.port == b.port
}

///|
/// Resolve a `Location` against the URL that produced it, per RFC 3986 §5.2.
///
/// A fragment-only reference keeps the current path and query. An absolute
/// URL supplies its scheme; a network-path reference (`//host/path`) inherits
/// the current scheme. Both remove literal dot segments from the path. A
/// query-only reference (`?q`) keeps the current path; a relative path is
/// resolved against the current directory.
fn resolve_redirect(base : Url, location : String) -> String {
  let location = fragmentless_reference(location).to_owned()
  if location.is_empty() {
    return base.to_string()
  }
  if location.find("://") is Some(end) &&
    canonical_http_scheme(location[:end]) is Some(_) {
    return resolve_authority_path(location, end + 3)
  }
  if location.has_prefix("//") {
    return base.scheme + ":" + resolve_authority_path(location, 2)
  }
  if location.has_prefix("?") {
    return base.scheme + "://" + base.authority + base.path + location
  }
  // A slash in a query value is data, not a path separator. Keep the query
  // unchanged when resolving the path against the current directory.
  let query_start = location.find("?").unwrap_or(location.length())
  let path = location[:query_start]
  let query = location[query_start:].to_owned()
  let origin = base.scheme + "://" + base.authority
  if path.has_prefix("/") {
    return origin + remove_dot_segments(path) + query
  }
  let dir = match last_index_of(base.path, '/'.to_int().to_uint16()) {
    Some(i) => base.path[:i + 1]
    None => "/"
  }
  origin + remove_dot_segments(dir + path.to_owned()) + query
}

///|
/// Apply the dot-segment removal from RFC 3986 §5.2.4 to an absolute path.
///
/// A trailing `.` or `..` keeps its trailing slash, which is what a browser
/// sends and what a server's index lookup expects.
fn remove_dot_segments(path : StringView) -> String {
  let out = []
  // Separate the initial root slash from meaningful empty path segments.
  for segment in path[1:].split("/") {
    if segment == "." {
      continue
    } else if segment == ".." {
      let _ = out.pop()
    } else {
      out.push(segment)
    }
  }
  if path.has_suffix("/.") || path.has_suffix("/..") {
    out.push("")
  }
  "/" + out.join("/")
}

///|
test "redirect keeps empty path segments" {
  let base = Url::parse("https://manual.test/docs/guide")
  assert_eq(
    resolve_redirect(base, "/reports//daily"),
    "https://manual.test/reports//daily",
  )
  assert_eq(
    resolve_redirect(base, "reports//daily/?sort=week"),
    "https://manual.test/docs/reports//daily/?sort=week",
  )
}

///|
test "a relative redirect resolves against the current directory" {
  let base = Url::parse("http://h/a/b/c")
  assert_eq(resolve_redirect(base, "d"), "http://h/a/b/d")
  assert_eq(resolve_redirect(base, "../d"), "http://h/a/d")
  assert_eq(resolve_redirect(base, "/x"), "http://h/x")
  assert_eq(resolve_redirect(base, "?q=1"), "http://h/a/b/c?q=1")
  assert_eq(resolve_redirect(base, "//other/p"), "http://other/p")
  assert_eq(resolve_redirect(base, "https://o/p"), "https://o/p")
}

///|
/// Remove request-content metadata when a redirect discards the old body
/// or rewrites the method to GET (RFC 9110 §15.4).
fn without_redirect_body_headers(
  headers : Array[(String, String)],
) -> Array[(String, String)] {
  let content = [
    "content-encoding", "content-language", "content-location", "content-type", "content-length",
    "digest", "last-modified",
  ]
  headers.filter(pair => {
    !content.any(name => @util.eq_ignore_case(pair.0, name))
  })
}

///|
test "redirect body header cleanup preserves response preferences" {
  let kept = without_redirect_body_headers([
    ("Content-ENCODING", "gzip"),
    ("Content-Language", "en"),
    ("Content-Location", "/old"),
    ("cOnTeNt-TyPe", "application/json"),
    ("Content-Length", "15"),
    ("Digest", "old digest"),
    ("Last-Modified", "old time"),
    ("Accept", "text/plain"),
    ("Accept-Language", "en"),
  ])
  assert_eq(kept, [("Accept", "text/plain"), ("Accept-Language", "en")])
}

///|
/// Drop the headers that must not cross an origin boundary. Names are matched
/// case-insensitively, as the wire treats them.
fn without_credentials(
  headers : Array[(String, String)],
  drop_request_id~ : Bool = false,
  drop_traceparent~ : Bool = false,
) -> Array[(String, String)] {
  let kept = []
  for pair in headers {
    let (name, _) = pair
    if !@util.eq_ignore_case(name, "authorization") &&
      !@util.eq_ignore_case(name, "cookie") &&
      !@util.eq_ignore_case(name, "proxy-authorization") &&
      !(drop_request_id && @util.eq_ignore_case(name, "x-request-id")) &&
      !(drop_traceparent && @util.eq_ignore_case(name, "traceparent")) {
      kept.push(pair)
    }
  }
  kept
}

///|
test "a cross-origin redirect strips credentials" {
  let headers = [
    ("Authorization", "Bearer secret"),
    ("Cookie", "session=abc"),
    ("X-Trace", "keep"),
  ]
  let kept = without_credentials(headers)
  assert_eq(kept.length(), 1)
  assert_eq(kept[0].0, "X-Trace")
}

///|
test "a redirect to a non-http scheme is identified" {
  assert_eq(reference_scheme("mailto:a@b"), Some("mailto"))
  assert_eq(reference_scheme("HTTPS://h/p"), Some("HTTPS"))
  assert_eq(reference_scheme("//h/p"), None)
  assert_eq(reference_scheme("/a:b"), None)
  assert_eq(reference_scheme("rel"), None)
}

///|
test "same origin requires scheme, host, and port to match" {
  let a = Url::parse("https://example.com/a")
  assert_true(same_origin(a, Url::parse("https://example.com:443/b")))
  assert_false(same_origin(a, Url::parse("http://example.com/b")))
  assert_false(same_origin(a, Url::parse("https://evil.com/b")))
  assert_false(same_origin(a, Url::parse("https://example.com:8443/b")))
}

///|
fn Url::to_string(self : Url) -> String {
  let query = if self.query.length() > 0 { "?" + self.query } else { "" }
  self.scheme + "://" + self.authority + self.path + query
}

///|
/// One request on a pooled or fresh connection, with cookie handling.
/// Return whether this hop used negotiated HTTPS for redirect field scope.
async fn Client::send_once(
  self : Client,
  request : Request,
  url : Url,
  full_url : String,
) -> (Response, Bool) raise ClientError {
  if self.forward_proxy is Some(proxy) {
    return (
      self.send_forward(
        request,
        proxy~,
        scoped_origin?=self.scoped_cookies.map(_ => url),
        buffered_url?=if request.verb == "POST" { Some(url) } else { None },
      ),
      false,
    )
  }
  if self.mux_eligible(request, url) {
    let ca = match self.tls_trust {
      CustomPemFile(path) => path
      _ => ""
    }
    if self.negotiated_idle.get((origin_of(url), ca)).unwrap_or([]).length() > 0 {
      return (self.send_negotiated(request, url), true)
    }
    return (self.send_h2_mux(request, url), true)
  }
  if self.negotiated_eligible(request, url) {
    return (self.send_negotiated(request, url), true)
  }
  if self.connect_proxy is Some(_) {
    raise Io("request is outside the configured HTTPS CONNECT scope")
  }
  let origin = origin_of(url)
  let path = if url.query.length() > 0 {
    url.path + "?" + url.query
  } else {
    url.path
  }
  let epoch = self.h2_epoch.val
  // Only an I/O failure on an idempotent request permits a fresh attempt.
  let attempt = timed_attempt(
    self.timeout_ms,
    () => self.checkout(origin, full_url),
    conn => self.request_on(conn, request, url, path),
    conn => conn.close(),
  ) catch {
    err => {
      let retryable = match err {
        ClientError::Io(_) => is_idempotent(request.verb)
        _ => false
      }
      if !retryable {
        raise err
      }
      let (fresh_conn, fresh_response) = timed_attempt(
        self.timeout_ms,
        () => self.connect(url),
        conn => self.request_on(conn, request, url, path),
        conn => conn.close(),
      )
      if physical_equal(epoch, self.h2_epoch.val) {
        self.return_connection(origin, fresh_conn, fresh_response)
      } else {
        fresh_conn.close()
      }
      return (fresh_response, false)
    }
  }
  if physical_equal(epoch, self.h2_epoch.val) {
    self.return_connection(origin, attempt.0, attempt.1)
  } else {
    attempt.0.close()
  }
  return (attempt.1, false)
}

///|
/// Distinguishes a deadline from a request error (a raised error must not be
/// mistaken for a timeout).
priv suberror ClientTimeout

///|
/// One attempt, bounded by the client's deadline.
async fn[C, R] timed_attempt(
  timeout_ms : Int32,
  acquire : async () -> C raise ClientError,
  exchange : async (C) -> R raise ClientError,
  discard : (C) -> Unit,
) -> R raise ClientError {
  let mut owned : C? = None
  defer (if owned is Some(conn) { discard(conn) })
  let result = @async.with_timeout(
    timeout_ms,
    async fn() {
      let conn = acquire()
      // Own the connection before checking cancellation. Acquisition may finish
      // its cleanup and still return a connection after cancellation arrives.
      owned = Some(conn)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      let result = exchange(conn)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      result
    },
    error=ClientTimeout,
  ) catch {
    ClientTimeout => raise ClientError::Timeout
    ClientError::_ as e => raise e
    _ => raise ClientError::Io("request failed")
  }
  owned = None
  result
}

///|
async fn Client::request_on(
  self : Client,
  conn : @net.ClientConnection,
  request : Request,
  url : Url,
  path : String,
) -> (@net.ClientConnection, Response) raise ClientError {
  let headers : Map[@net.CaseInsensitiveString, String] = Map([])
  headers[@net.CaseInsensitiveString("Host")] = url.authority
  // No automatic decompression: the caller decides, and a body this package
  // does not decode must not arrive pre-decoded out of view.
  headers[@net.CaseInsensitiveString("Accept-Encoding")] = "identity"
  for pair in request.headers {
    let (k, v) = pair
    headers[@net.CaseInsensitiveString(k)] = v
  }
  match self.request_cookie_header(url) {
    Some(cookie) => headers[@net.CaseInsensitiveString("Cookie")] = cookie
    None => ()
  }
  let verb = match request.verb {
    "GET" => @net.RequestMethod::Get
    "HEAD" => @net.RequestMethod::Head
    "POST" => @net.RequestMethod::Post
    "PUT" => @net.RequestMethod::Put
    "DELETE" => @net.RequestMethod::Delete
    "OPTIONS" => @net.RequestMethod::Options
    "PATCH" => @net.RequestMethod::Patch
    other => @net.RequestMethod::Extension(other)
  }
  conn.request(verb, path, extra_headers=headers) catch {
    _ => raise ClientError::Io("request failed")
  }
  if request.body.length() > 0 {
    conn.write(request.body) catch {
      _ => raise ClientError::Io("body write failed")
    }
  }
  let header = conn.end_request() catch {
    _ => raise ClientError::Io("no response")
  }
  // Read the body in chunks so a hostile or misconfigured server cannot make
  // the client buffer without bound.
  let body_buf = @buffer.Buffer()
  for ;; {
    let chunk = conn.read() catch {
      _ => raise ClientError::Io("body read failed")
    }
    match chunk {
      None => break
      Some(data) => {
        if body_buf.length().to_int64() + data.length().to_int64() >
          self.max_body_bytes {
          raise ClientError::BodyTooLarge(self.max_body_bytes)
        }
        body_buf.write_bytesview(data)
      }
    }
  }
  let body = body_buf.to_bytes()
  let out_headers = []
  for pair in header.headers {
    let (k, v) = pair
    out_headers.push((@util.to_lower(k.to_string()), v))
    if @util.eq_ignore_case(k.to_string(), "set-cookie") &&
      (self.scoped_cookies is None || header.cookies.is_empty()) {
      self.receive_cookie(url, v)
    }
  }
  // The transport parses `Set-Cookie` into structured values; take them from
  // there too, because a parser that moved them out of `headers` would leave
  // this client storing nothing.
  for cookie in header.cookies {
    let name = cookie.name
    let value = cookie.value
    match self.scoped_cookies {
      None => self.store_cookie(url.host, name + "=" + value)
      Some(jar) =>
        jar.record(
          url,
          name,
          value,
          cookie.path,
          cookie.max_age,
          cookie.domain,
          cookie.expires_raw,
          cookie.secure,
        )
    }
  }
  (
    conn,
    { status: header.code, headers: out_headers, body, url: url.to_string(), },
  )
}

///|
async fn Client::connect(
  self : Client,
  url : Url,
) -> @net.ClientConnection raise ClientError {
  let base = url.scheme + "://" + url.authority + "/"
  @net.ClientConnection::ClientConnection(base, trust=self.tls_trust) catch {
    _ => raise ClientError::Connect("cannot connect to " + url.authority)
  }
}

///|
/// Take an idle connection for `origin`, or open one.
async fn Client::checkout(
  self : Client,
  origin : String,
  full_url : String,
) -> @net.ClientConnection raise ClientError {
  let url = Url::parse(full_url)
  match self.idle.get(origin) {
    Some(list) =>
      if list.length() > 0 {
        let conn = list[list.length() - 1]
        let rest = []
        let last = list.length() - 1
        for i in 0..<last {
          rest.push(list[i])
        }
        self.idle[origin] = rest
        return conn
      }
    None => ()
  }
  self.connect(url)
}

///|
/// Pool a persistent connection, closing the oldest one beyond the cap.
/// A peer that announced close cannot serve the next request: an idempotent
/// retry could hide that mistake, but a following POST must not rely on retry.
fn Client::return_connection(
  self : Client,
  origin : String,
  conn : @net.ClientConnection,
  response : Response,
) -> Unit {
  if response.header("Connection") is Some(field) {
    for token in @http.split_list(field) {
      if @http.ascii_eq_ignore_case(token, "close") {
        conn.close()
        return
      }
    }
  }
  let list = match self.idle.get(origin) {
    Some(l) => l
    None => []
  }
  let mut next = []
  for c in list {
    next.push(c)
  }
  next.push(conn)
  let negotiated_count = self.idle_count_for_origin(origin) - list.length()
  while !next.is_empty() &&
        next.length() + negotiated_count > self.max_idle_per_host {
    let oldest = next[0]
    let rest = []
    for i in 1..<next.length() {
      rest.push(next[i])
    }
    next = rest
    oldest.close()
  }
  self.idle[origin] = next
}

///|
/// The number of idle connections held across all origins. Used by tests and a
/// health endpoint; a caller never needs it in a request path.
pub fn Client::pool_size(self : Client) -> Int32 {
  let mut total = self.h2_idle.length() + self.h2_mux.length()
  for origin in self.idle.keys() {
    match self.idle.get(origin) {
      Some(list) => total = total + list.length()
      None => ()
    }
  }
  for _, list in self.negotiated_idle {
    total += list.length()
  }
  total
}

///|
/// Close every idle connection, including those shared with option variants.
/// An HTTP/1.1 request already using a connection may still complete,
/// but its connection is not returned to the idle pool.
/// Call at shutdown.
pub fn Client::close(self : Client) -> Unit {
  for origin in self.idle.keys() {
    match self.idle.get(origin) {
      Some(list) =>
        for conn in list {
          conn.close()
        }
      None => ()
    }
  }
  // Option variants retain this map. Clear it in place so none of them can
  // borrow the connections just closed above.
  self.idle.clear()
  for _, list in self.negotiated_idle {
    for lease in list {
      lease.close()
    }
  }
  self.negotiated_idle.clear()
  self.h2_epoch.val = Ref(false)
  for _, (_, _, lease) in self.h2_idle {
    lease.close()
  }
  self.h2_idle.clear()
  for _, entry in self.h2_mux {
    entry.session.abort_session(MuxClosed)
  }
  self.h2_mux.clear()
}

///|
/// The cookies to send to `host` over `scheme`. A cookie set with `Secure` is
/// withheld from an `http` request, so a redirect that downgrades the scheme
/// cannot leak it (RFC 6265 §8.6).
fn Client::cookie_header(
  self : Client,
  host : String,
  scheme : String,
) -> String? {
  match self.cookies.get(host) {
    Some(values) =>
      if values.length() == 0 {
        None
      } else {
        let usable = []
        for pair in values {
          let name = match pair.find("=") {
            Some(i) => pair[:i].to_owned()
            None => pair
          }
          let is_secure = match self.secure_cookies.get(host) {
            Some(names) =>
              match names.get(name) {
                Some(s) => s
                None => false
              }
            None => false
          }
          if !(scheme == "http" && is_secure) {
            usable.push(pair)
          }
        }
        if usable.length() == 0 {
          None
        } else {
          Some(usable.join("; "))
        }
      }
    None => None
  }
}

///|
/// Whether a `Set-Cookie` value carries the `Secure` attribute. The attribute
/// lives after the first `;`, so it is not part of the stored `name=value`.
fn is_secure_cookie(set_cookie : StringView) -> Bool {
  let attrs = match set_cookie.find(";") {
    Some(i) => set_cookie[i + 1:]
    None => return false
  }
  for part in attrs.split(";") {
    if @util.eq_ignore_case(part.trim(), "secure") {
      return true
    }
  }
  false
}

///|
/// Store one `Set-Cookie` value, replacing an existing cookie with the same
/// name. Only the `name=value` pair is kept: attributes are the server's
/// enforcement, and a client that re-sends them is wrong.
///
/// The host-keyed jar honors explicit Max-Age=0 removal, but does not model
/// `Path`, `Domain`, or timed expiry; it is
/// a single service's request helper, not a browser cookie store. The `Secure`
/// attribute is remembered so the cookie is withheld from an `http` request.
fn Client::store_cookie(
  self : Client,
  host : String,
  set_cookie : String,
) -> Unit {
  let pair = match set_cookie.find(";") {
    Some(i) => set_cookie[:i].to_owned()
    None => set_cookie
  }
  let name = match pair.find("=") {
    Some(i) => pair[:i]
    None => return
  }
  let list = match self.cookies.get(host) {
    Some(l) => l
    None => []
  }
  let next = []
  for existing in list {
    let existing_name = match existing.find("=") {
      Some(i) => existing[:i]
      None => existing
    }
    if existing_name != name {
      next.push(existing)
    }
  }
  let attrs = match set_cookie.find(";") {
    Some(i) => set_cookie[i + 1:]
    None => ""[:]
  }
  let mut max_age = None
  for attr in attrs.split(";") {
    if attr.find("=") is Some(i) &&
      @util.eq_ignore_case(attr[:i].trim(), "max-age") {
      max_age = Some(attr[i + 1:].trim())
    }
  }
  if max_age is Some("0") {
    self.cookies[host] = next
    if self.secure_cookies.get(host) is Some(names) {
      names.remove(name.to_owned())
    }
    return
  }
  next.push(pair)
  self.cookies[host] = next
  if is_secure_cookie(set_cookie) {
    let names = match self.secure_cookies.get(host) {
      Some(m) => m
      None => Map([])
    }
    names[name.to_owned()] = true
    self.secure_cookies[host] = names
  }
}

///|
test "redirect fragments keep the current path and query" {
  let base = Url::parse("https://manual.test/docs/guide?lang=fr")
  let target = resolve_redirect(base, "#overview")
  assert_eq(target, "https://manual.test/docs/guide?lang=fr")
  let url = Url::parse(target)
  assert_eq(url.path, "/docs/guide")
  assert_eq(url.query, "lang=fr")
}

///|
test "redirect fragment text does not affect scheme or relative path" {
  let base = Url::parse("https://manual.test/docs/guide?lang=fr")
  let reference = "chapters#section:overview/intro"
  assert_eq(reference_scheme(reference), None)
  assert_eq(
    resolve_redirect(base, reference),
    "https://manual.test/docs/chapters",
  )
  assert_eq(
    resolve_redirect(base, "?lang=en#overview"),
    "https://manual.test/docs/guide?lang=en",
  )
  assert_eq(
    resolve_redirect(base, "//archive.test/guide#overview"),
    "https://archive.test/guide",
  )
  assert_eq(
    resolve_redirect(base, "https://manual.test/help#overview"),
    "https://manual.test/help",
  )
}

///|
test "negotiated cross-origin redirects drop correlation metadata without changing legacy" {
  let headers = [
    ("X-ReQuEsT-Id", "catalog-ops.42_A"),
    ("TrAcEpArEnT", "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"),
    ("Accept", "text/plain"),
  ]
  assert_eq(without_credentials(headers), headers)
  assert_eq(
    without_credentials(headers, drop_request_id=true, drop_traceparent=true),
    [("Accept", "text/plain")],
  )
}

///|
test "conditional write redirect keeps legacy policy and scopes the precondition" {
  let headers = [("iF-MaTcH", "\"edition-2\""), ("Accept", "text/plain")]
  assert_eq(conditional_write_redirect_headers(headers, false, "PUT"), headers)
  assert_eq(conditional_write_redirect_headers(headers, true, "GET"), [
    ("Accept", "text/plain"),
  ])
  let redirected = Ok(conditional_write_redirect_headers(headers, true, "PUT")) catch {
    BadRedirect(_) => Err(())
    err => raise err
  }
  assert_true(redirected is Err(_))
}
