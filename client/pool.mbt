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
/// Deliberately not here: HTTP/2 (the transport negotiates HTTP/1.1) and
/// proxies. A stale-connection retry happens only for idempotent methods.
pub struct Client {
  /// Idle connections keyed by origin.
  mut idle : Map[String, Array[@net.ClientConnection]]
  /// The most idle connections kept per origin.
  max_idle_per_host : Int32
  /// Cookies keyed by host name.
  cookies : Map[String, Array[String]]
  /// How many redirects to follow.
  max_redirects : Int32
  /// Per-attempt deadline for connect + send + read, in milliseconds.
  timeout_ms : Int32
  /// The largest response body accepted, in bytes.
  max_body_bytes : Int64
}

///|
pub fn Client::new() -> Client {
  {
    idle: Map([]),
    max_idle_per_host: 4,
    cookies: Map([]),
    max_redirects: 5,
    timeout_ms: 30_000,
    max_body_bytes: 16L * 1024L * 1024L,
  }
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
/// Whether a method may be retried without risking a duplicate side effect.
fn is_idempotent(verb : String) -> Bool {
  verb == "GET" ||
  verb == "HEAD" ||
  verb == "PUT" ||
  verb == "DELETE" ||
  verb == "OPTIONS" ||
  verb == "TRACE"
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
    let response = self.send_once(current, url, url.to_string())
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
    let next_url = if location.has_prefix("http://") ||
      location.has_prefix("https://") {
      location
    } else if location.has_prefix("/") {
      url.scheme + "://" + url.authority + location
    } else {
      // Relative to the current path's directory.
      let dir = match last_index_of(url.path, '/'.to_int().to_uint16()) {
        Some(i) => url.path[:i + 1].to_owned()
        None => "/"
      }
      url.scheme + "://" + url.authority + dir + location
    }
    let next = Url::parse(next_url)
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
    current = { verb, url: next_url, headers: current.headers, body, }
    url = next
  }
}

///|
fn Url::to_string(self : Url) -> String {
  let query = if self.query.length() > 0 { "?" + self.query } else { "" }
  self.scheme + "://" + self.authority + self.path + query
}

///|
/// One request on a pooled or fresh connection, with cookie handling.
async fn Client::send_once(
  self : Client,
  request : Request,
  url : Url,
  full_url : String,
) -> Response raise ClientError {
  let origin = origin_of(url)
  let path = if url.query.length() > 0 {
    url.path + "?" + url.query
  } else {
    url.path
  }
  let conn = self.checkout(origin, full_url)
  // A connection that fails mid-request may be stale (the server closed it
  // while it sat idle). Retrying is only safe for idempotent methods: a POST
  // whose request reached the server would otherwise be applied twice.
  let attempt = self.timed(request, url, path, conn) catch {
    err => {
      conn.close()
      // Only a transport-level failure on an idempotent method is worth
      // retrying. A timeout, an oversized response, or a bad URL is final; and
      // a non-idempotent method may already have had its effect.
      let retryable = match err {
        ClientError::Io(_) => is_idempotent(request.verb)
        _ => false
      }
      if !retryable {
        raise err
      }
      let fresh = self.connect(url)
      // Close the fresh connection if the retry raises; on success it is
      // returned to the pool below.
      errdefer fresh.close()
      let (fresh_conn, fresh_response) = self.timed(request, url, path, fresh)
      self.return_connection(origin, fresh_conn)
      return fresh_response
    }
  }
  self.return_connection(origin, attempt.0)
  return attempt.1
}

///|
/// Distinguishes a deadline from a request error (a raised error must not be
/// mistaken for a timeout).
priv suberror ClientTimeout

///|
/// One attempt, bounded by the client's deadline.
async fn Client::timed(
  self : Client,
  request : Request,
  url : Url,
  path : String,
  conn : @net.ClientConnection,
) -> (@net.ClientConnection, Response) raise ClientError {
  @async.with_timeout(
    self.timeout_ms,
    async fn() { self.request_on(conn, request, url, path) },
    error=ClientTimeout,
  ) catch {
    ClientTimeout => raise ClientError::Timeout
    ClientError::_ as e => raise e
    _ => raise ClientError::Io("request failed")
  }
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
  match self.cookie_header(url.host) {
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
    if @util.eq_ignore_case(k.to_string(), "set-cookie") {
      self.store_cookie(url.host, v)
    }
  }
  // The transport parses `Set-Cookie` into structured values; take them from
  // there too, because a parser that moved them out of `headers` would leave
  // this client storing nothing.
  for cookie in header.cookies {
    let name = cookie.name
    let value = cookie.value
    self.store_cookie(url.host, name + "=" + value)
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
  ignore(self)
  let base = url.scheme + "://" + url.authority + "/"
  @net.ClientConnection::ClientConnection(base) catch {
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
/// Return a connection to the idle list, closing the oldest beyond the cap.
fn Client::return_connection(
  self : Client,
  origin : String,
  conn : @net.ClientConnection,
) -> Unit {
  let list = match self.idle.get(origin) {
    Some(l) => l
    None => []
  }
  let mut next = []
  for c in list {
    next.push(c)
  }
  next.push(conn)
  while next.length() > self.max_idle_per_host {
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
  let mut total = 0
  for origin in self.idle.keys() {
    match self.idle.get(origin) {
      Some(list) => total = total + list.length()
      None => ()
    }
  }
  total
}

///|
/// Close every idle connection. Call at shutdown.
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
  self.idle = Map([])
}

///|
fn Client::cookie_header(self : Client, host : String) -> String? {
  match self.cookies.get(host) {
    Some(values) =>
      if values.length() == 0 {
        None
      } else {
        Some(values.join("; "))
      }
    None => None
  }
}

///|
/// Store one `Set-Cookie` value, replacing an existing cookie with the same
/// name. Only the `name=value` pair is kept: attributes are the server's
/// enforcement, and a client that re-sends them is wrong.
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
  next.push(pair)
  self.cookies[host] = next
}
