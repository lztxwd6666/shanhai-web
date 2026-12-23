///|
fn Client::mux_trust_key(self : Client) -> String? {
  match self.tls_trust {
    @tls.SystemRoot => Some("system")
    @tls.CustomPemFile(path) if !path.is_empty() => Some("ca:" + path)
    _ => None
  }
}

///|
fn Client::mux_transport_ok(
  self : Client,
  url : Url,
  allow_jar~ : Bool = false,
  allow_connect~ : Bool = false,
  require_idle~ : Bool = true,
  validate_jar~ : Bool = true,
) -> Bool {
  let trust = match self.mux_trust_key() {
    Some(key) => key
    None => return false
  }
  let custom_root = if trust == "system" { 0 } else { 1 }
  let cookie = if validate_jar { self.request_cookie_header(url) } else { None }
  if url.scheme != "https" ||
    url.port < 1 ||
    url.port > 65535 ||
    (!allow_connect && self.connect_proxy is Some(_)) ||
    self.forward_proxy is Some(_) ||
    self.timeout_ms <= 0 ||
    self.max_body_bytes < 0L ||
    self.max_body_bytes > 2147483647L ||
    (require_idle && self.max_idle_per_host <= 0) ||
    verified_client_available(custom_root, 1) != 1 ||
    !mux_cookie_eligible(cookie) ||
    (!allow_jar && cookie is Some(_)) ||
    !url.path.has_prefix("/") ||
    !(url.path + url.query).iter().all(c => c >= '!' && c <= '~') ||
    !url.host
    .iter()
    .all(c => {
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '.' ||
      c == '-'
    }) ||
    !url.host.iter().any(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
    return false
  }
  true
}

///|
fn mux_cookie_eligible(cookie : String?) -> Bool {
  match cookie {
    None => true
    Some(value) =>
      value.length() <= 4096 &&
      @utf8.encode(value).length() <= 4096 &&
      @http.valid_field_value(value)
  }
}

///|
fn Client::mux_eligible(self : Client, request : Request, url : Url) -> Bool {
  if !self.mux_transport_ok(url, allow_jar=true) {
    return false
  }
  try {
    ignore(default_https_request_shape(request))
    true
  } catch {
    _ => false
  }
}

///|
fn h2_mux_fresh(opened : Int64, now : Int64) -> Bool {
  opened >= 0L && now >= opened && now - opened < 120_000L
}

///|
priv enum MuxNegotiation {
  // A false pool flag transfers exclusive retirement to the caller.
  ReadyH2(H2MuxSession, Bool)
  FallbackH1(HttpsClientLease)
}

///|
/// Reserve admission for one pool key, not for unrelated origins. Count
/// waiters as well as the owner so cancellation cannot split the gate.
priv struct H2MuxAdmission {
  lock : @async.Mutex
  mut users : Int32
}

///|
fn Client::reserve_h2_mux_admission(
  self : Client,
  key : String,
) -> H2MuxAdmission {
  let admission = self.h2_mux_admissions.get_or_init(key, () => {
    lock: @async.Mutex::Mutex(),
    users: 0,
  })
  admission.users += 1
  admission
}

///|
fn Client::release_h2_mux_admission(
  self : Client,
  key : String,
  admission : H2MuxAdmission,
) -> Unit {
  admission.users -= 1
  if admission.users == 0 {
    self.h2_mux_admissions.remove(key)
  }
}

///|
async fn Client::mux_session_for(
  self : Client,
  url : Url,
  key : String,
  epoch : Ref[Bool],
) -> MuxNegotiation raise ClientError {
  let ca = match self.tls_trust {
    @tls.CustomPemFile(path) => path
    _ => ""
  }
  let admission = self.reserve_h2_mux_admission(key)
  defer self.release_h2_mux_admission(key, admission)
  admission.lock.acquire()
  defer admission.lock.release()
  let now = @async.now()
  match
    (if physical_equal(epoch, self.h2_epoch.val) {
      self.h2_mux.get(key)
    } else {
      None
    }) {
    Some(entry) =>
      if entry.session.usable() && h2_mux_fresh(entry.opened_at, now) {
        if entry.session.active_streams > 0 || entry.session.pool_borrowers > 0 {
          entry.session.pool_borrowers += 1
          return ReadyH2(entry.session, true)
        }
        let live = @async.with_timeout(
          (self.timeout_ms / 4).max(1).min(250),
          () => entry.session.probe(),
          error=ClientError::Timeout,
        ) catch {
          _ => false
        }
        if live &&
          entry.session.usable() &&
          physical_equal(epoch, self.h2_epoch.val) {
          entry.session.pool_borrowers += 1
          return ReadyH2(entry.session, true)
        }
        entry.session.abort_session(MuxClosed)
        if physical_equal(epoch, self.h2_epoch.val) {
          self.h2_mux.remove(key)
        }
      } else {
        entry.session.abort_session(MuxClosed)
        if physical_equal(epoch, self.h2_epoch.val) {
          self.h2_mux.remove(key)
        }
      }
    None => ()
  }
  let raw = @server.TcpTransport::connect_host(
    url.host,
    port=url.port.to_uint16(),
    timeout_ms=self.timeout_ms,
  ) catch {
    @server.TcpConnectError::Timeout => raise ClientError::Timeout
    _ => raise ClientError::Connect("cannot connect to HTTPS origin")
  }
  let lease = HttpsClientLease::open_direct(raw, url.host, ca) catch {
    ClientError::_ as error => raise error
    _ => raise ClientError::Connect("HTTPS TLS negotiation failed")
  }
  if lease.protocol is H1 {
    return FallbackH1(lease)
  }
  let session = H2MuxSession::open(lease) catch {
    MuxIssue(issue) => raise issue.client_error()
    MuxFrame(_) => raise ClientError::Io("HTTPS HTTP/2 startup failed")
  }
  let pooled = physical_equal(epoch, self.h2_epoch.val)
  if pooled {
    session.pool_borrowers += 1
    self.h2_mux[key] = { opened_at: now, session, }
  }
  ReadyH2(session, pooled)
}

///|
/// Detach one truly idle session; do not wait for any caller or acquire a
/// second connection here. A producer may recursively use this same Client.
fn Client::checkout_h2_upload(
  self : Client,
  key : String,
  epoch : Ref[Bool],
) -> H2MuxPoolEntry? {
  guard !self.h2_mux_admissions.contains(key) &&
    physical_equal(epoch, self.h2_epoch.val) &&
    self.h2_mux.get(key) is Some(entry) &&
    entry.session.usable() &&
    entry.session.pool_borrowers == 0 &&
    entry.session.active_streams == 0 &&
    h2_mux_fresh(entry.opened_at, @async.now()) else {
    return None
  }
  self.h2_mux.remove(key)
  Some(entry)
}

///|
/// Do not block a finished upload on pool insertion or disturb a replacement.
fn Client::return_h2_upload(
  self : Client,
  key : String,
  epoch : Ref[Bool],
  entry : H2MuxPoolEntry,
) -> Bool {
  guard !self.h2_mux_admissions.contains(key) &&
    physical_equal(epoch, self.h2_epoch.val) &&
    !self.h2_mux.contains(key) &&
    entry.session.usable() &&
    entry.session.pool_borrowers == 0 &&
    entry.session.active_streams == 0 &&
    h2_mux_fresh(entry.opened_at, @async.now()) else {
    return false
  }
  self.h2_mux[key] = entry
  true
}

///|
fn mux_retryable_error(error : ClientError) -> Bool {
  match error {
    ClientError::Io(message) =>
      message.contains("connection closed") ||
      message.contains("connection goaway") ||
      message.contains("connection failed")
    _ => false
  }
}

///|
fn Client::remove_mux_session(self : Client, key : String) -> Unit {
  if self.h2_mux.get(key) is Some(entry) {
    entry.session.abort_session(MuxClosed)
    self.h2_mux.remove(key)
  }
}

///|
async fn Client::send_h2_mux(
  self : Client,
  request : Request,
  url : Url,
) -> Response raise ClientError {
  let (verb, upload, accept, get_fields) = default_https_request_shape(request)
  let trust = self.mux_trust_key().unwrap_or("system")
  let key = origin_of(url) + "|" + trust
  let max_body = if verb is @http.Head {
    0
  } else {
    self.max_body_bytes.min(2147483647L).to_int()
  }
  // A written bearer request is not replayed automatically, even for GET/HEAD.
  let idempotent = (request.verb == "GET" || request.verb == "HEAD") &&
    !get_fields.any(pair => pair.0 == "authorization")
  let epoch = self.h2_epoch.val
  let mut attempt = 0
  for ;; {
    attempt += 1
    let mut borrowed = None
    let outcome = @async.with_timeout(
      self.timeout_ms,
      () => {
        match self.mux_session_for(url, key, epoch) {
          FallbackH1(lease) =>
            Ok(
              self.send_negotiated(
                request,
                url,
                initial_lease=lease,
                pool_epoch=epoch,
              ),
            )
          ReadyH2(session, pooled) => {
            defer (if pooled {
              session.pool_borrowers -= 1
            } else {
              session.abort_session(MuxClosed)
            })
            if pooled {
              borrowed = Some(session)
            }
            // Assemble a fresh field list for each dispatch, not for the
            // session. Use the existing host/scheme jar and stateless encoder.
            let cookie = self.request_cookie_header(url)
            guard mux_cookie_eligible(cookie) else {
              raise ClientError::Io(
                "stored cookie exceeds the negotiated request shape",
              )
            }
            let fields = get_fields.copy()
            if cookie is Some(value) {
              fields.push(("cookie", value))
            }
            let response = session.exchange(
              url,
              verb,
              upload,
              accept,
              max_body,
              get_fields=fields,
            )
            for (name, value) in response.headers {
              if @util.eq_ignore_case(name, "set-cookie") {
                self.receive_cookie(url, value)
              }
            }
            Ok(response)
          }
        }
      },
      error=ClientError::Timeout,
    ) catch {
      ClientError::_ as error => Err(error)
      _ => Err(ClientError::Io("HTTPS HTTP/2 multiplex exchange failed"))
    }
    match outcome {
      Ok(response) => return response
      Err(error) => {
        if idempotent &&
          attempt == 1 &&
          physical_equal(epoch, self.h2_epoch.val) &&
          mux_retryable_error(error) {
          if borrowed is Some(previous) &&
            self.h2_mux.get(key) is Some(entry) &&
            physical_equal(previous, entry.session) {
            self.remove_mux_session(key)
          }
          continue
        }
        raise error
      }
    }
  }
}

///|
fn h2_upload_valid_content_type(content_type : String) -> Bool {
  !content_type.is_empty() &&
  content_type.length() <= 256 &&
  @http.valid_field_value(content_type) &&
  @http.trim_field_ows(content_type).length() == content_type.length()
}

///|
fn h2_upload_accept(request : Request) -> String? raise ClientError {
  let mut accept = None
  for (name, value) in request.headers {
    if @util.eq_ignore_case(name, "accept") &&
      accept is None &&
      https2_valid_accept(value) {
      accept = Some(value)
    } else {
      raise Io("streaming upload allows only one optional Accept header")
    }
  }
  accept
}

///|
/// Stream a POST request body into one multiplexed verified HTTPS/2 stream.
/// `next_chunk` is called when flow credit allows sending more DATA, or to
/// confirm EOF once the declared `content_length` has been sent.
/// A `None` result ends the upload; any supplied length must match.
/// The request has an empty buffered body and may carry only one optional
/// Accept header. Requires direct verified HTTPS HTTP/2; no proxy, fallback,
/// redirect, or retry is attempted.
pub async fn Client::send_h2_upload(
  self : Client,
  request : Request,
  content_type~ : String,
  content_length? : Int64,
  next_chunk~ : async () -> Bytes?,
) -> Response raise ClientError {
  let url = Url::parse(request.url)
  guard request.verb == "POST" && request.body.is_empty() else {
    raise Io("streaming upload requires POST with an empty buffered body")
  }
  guard self.mux_transport_ok(url) else {
    raise Io("streaming upload requires direct verified HTTPS HTTP/2")
  }
  guard h2_upload_valid_content_type(content_type) else {
    raise Io("streaming upload requires a valid Content-Type")
  }
  match content_length {
    Some(length) =>
      if length < 0L {
        raise Io("streaming upload content-length must be nonnegative")
      }
    None => ()
  }
  let accept = h2_upload_accept(request)
  let trust = self.mux_trust_key().unwrap_or("system")
  let key = origin_of(url) + "|" + trust
  let max_body = self.max_body_bytes.min(2147483647L).to_int()
  let epoch = self.h2_epoch.val
  let response = @async.with_timeout(
    self.timeout_ms,
    () => {
      match self.mux_session_for(url, key, epoch) {
        FallbackH1(lease) => {
          lease.close()
          raise ClientError::Io("streaming upload requires HTTP/2 ALPN")
        }
        ReadyH2(session, pooled) => {
          defer (if pooled {
            session.pool_borrowers -= 1
          } else {
            session.abort_session(MuxClosed)
          })
          session.exchange_upload(
            url, content_type, content_length, next_chunk, accept, max_body,
          )
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as error => raise error
    _ => raise ClientError::Io("HTTPS HTTP/2 streaming upload failed")
  }
  for (name, value) in response.headers {
    if @util.eq_ignore_case(name, "set-cookie") {
      self.receive_cookie(url, value)
    }
  }
  response
}

///|
test "HTTP2 admission reservations isolate keys and retain waiters" {
  let client = Client::new()
  let catalog_key = "https://catalog.test|system"
  let reports_key = "https://reports.test|system"
  let catalog = client.reserve_h2_mux_admission(catalog_key)
  let waiter = client.reserve_h2_mux_admission(catalog_key)
  let reports = client.reserve_h2_mux_admission(reports_key)
  assert_true(catalog.lock.try_acquire())
  assert_false(waiter.lock.try_acquire())
  assert_true(reports.lock.try_acquire())
  reports.lock.release()
  client.release_h2_mux_admission(reports_key, reports)
  assert_false(client.h2_mux_admissions.contains(reports_key))
  catalog.lock.release()
  client.release_h2_mux_admission(catalog_key, catalog)
  assert_true(client.h2_mux_admissions.contains(catalog_key))
  assert_true(waiter.lock.try_acquire())
  waiter.lock.release()
  client.release_h2_mux_admission(catalog_key, waiter)
  assert_true(client.h2_mux_admissions.is_empty())
}
