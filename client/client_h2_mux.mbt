///|
fn Client::mux_trust_key(self : Client) -> String? {
  match self.tls_trust {
    @tls.SystemRoot => Some("system")
    @tls.CustomPemFile(path) if !path.is_empty() => Some("ca:" + path)
    _ => None
  }
}

///|
fn Client::mux_transport_ok(self : Client, url : Url) -> Bool {
  let trust = match self.mux_trust_key() {
    Some(key) => key
    None => return false
  }
  let custom_root = if trust == "system" { 0 } else { 1 }
  if url.scheme != "https" ||
    url.port < 1 ||
    url.port > 65535 ||
    self.connect_proxy is Some(_) ||
    self.forward_proxy is Some(_) ||
    self.timeout_ms <= 0 ||
    self.max_body_bytes < 0L ||
    self.max_body_bytes > 2147483647L ||
    self.max_idle_per_host <= 0 ||
    verified_client_available(custom_root, 1) != 1 ||
    !@http.valid_field_value(
      self.cookie_header(url.host, url.scheme).unwrap_or(""),
    ) ||
    self.cookie_header(url.host, url.scheme) is Some(_) ||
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
fn Client::mux_eligible(self : Client, request : Request, url : Url) -> Bool {
  if !self.mux_transport_ok(url) {
    return false
  }
  try {
    ignore(https2_request_shape(request))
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
async fn Client::mux_session_for(
  self : Client,
  url : Url,
  key : String,
) -> H2MuxSession? raise ClientError {
  let ca = match self.tls_trust {
    @tls.CustomPemFile(path) => path
    _ => ""
  }
  self.h2_mux_lock.acquire()
  defer self.h2_mux_lock.release()
  let now = @async.now()
  match self.h2_mux.get(key) {
    Some(entry) =>
      if entry.session.usable() && h2_mux_fresh(entry.opened_at, now) {
        if entry.session.active_streams > 0 {
          return Some(entry.session)
        }
        let live = @async.with_timeout(
          (self.timeout_ms / 4).max(1).min(250),
          () => entry.session.probe(),
          error=ClientError::Timeout,
        ) catch {
          _ => false
        }
        if live && entry.session.usable() {
          return Some(entry.session)
        }
        entry.session.abort_session(MuxClosed)
        self.h2_mux.remove(key)
      } else {
        entry.session.abort_session(MuxClosed)
        self.h2_mux.remove(key)
      }
    None => ()
  }
  let raw : &@server.Transport = @server.TcpTransport::connect_host(
    url.host,
    port=url.port.to_uint16(),
    timeout_ms=self.timeout_ms,
  ) catch {
    @server.TcpConnectError::Timeout => raise ClientError::Timeout
    _ => raise ClientError::Connect("cannot connect to HTTPS origin")
  }
  let lease = HttpsClientLease::open(raw, url.host, ca) catch {
    ClientError::_ as error => raise error
    _ => raise ClientError::Connect("HTTPS TLS negotiation failed")
  }
  let maybe_session = H2MuxSession::open(lease) catch {
    MuxIssue(issue) => raise issue.client_error()
    MuxFrame(_) => raise ClientError::Io("HTTPS HTTP/2 startup failed")
  }
  match maybe_session {
    None => None
    Some(session) => {
      self.h2_mux[key] = { opened_at: now, session, }
      Some(session)
    }
  }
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
  let (verb, upload, accept) = https2_request_shape(request)
  let trust = self.mux_trust_key().unwrap_or("system")
  let key = origin_of(url) + "|" + trust
  let max_body = if verb is @http.Head {
    0
  } else {
    self.max_body_bytes.min(2147483647L).to_int()
  }
  let idempotent = request.verb == "GET" || request.verb == "HEAD"
  let mut attempt = 0
  for ;; {
    attempt += 1
    let outcome = @async.with_timeout(
      self.timeout_ms,
      () => {
        let session = self.mux_session_for(url, key)
        match session {
          None => Ok(None)
          Some(session) =>
            Ok(Some(session.exchange(url, verb, upload, accept, max_body)))
        }
      },
      error=ClientError::Timeout,
    ) catch {
      ClientError::_ as error => Err(error)
      _ => Err(ClientError::Io("HTTPS HTTP/2 multiplex exchange failed"))
    }
    match outcome {
      Ok(None) =>
        // The peer negotiated HTTP/1.1; use the existing persistent path.
        return self.send_negotiated(request, url)
      Ok(Some(response)) => {
        for (name, value) in response.headers {
          if @util.eq_ignore_case(name, "set-cookie") {
            self.store_cookie(url.host, value)
          }
        }
        return response
      }
      Err(error) => {
        if idempotent && attempt == 1 && mux_retryable_error(error) {
          self.remove_mux_session(key)
          continue
        }
        raise error
      }
    }
  }
}

///|
/// Stream a POST request body into one multiplexed verified HTTPS/2 stream.
/// `next_chunk` is called only when the peer's connection and stream windows
/// permit more DATA, giving bounded memory and flow-control backpressure; a
/// `None` result ends the upload and validates optional `content_length`.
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
  guard !content_type.is_empty() &&
    content_type.length() <= 256 &&
    @http.valid_field_value(content_type) &&
    @http.trim_field_ows(content_type).length() == content_type.length() else {
    raise Io("streaming upload requires a valid Content-Type")
  }
  match content_length {
    Some(length) =>
      if length < 0L {
        raise Io("streaming upload content-length must be nonnegative")
      }
    None => ()
  }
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
  let trust = self.mux_trust_key().unwrap_or("system")
  let key = origin_of(url) + "|" + trust
  let max_body = self.max_body_bytes.min(2147483647L).to_int()
  let response = @async.with_timeout(
    self.timeout_ms,
    () => {
      let session = self.mux_session_for(url, key)
      match session {
        None => raise ClientError::Io("streaming upload requires HTTP/2 ALPN")
        Some(session) =>
          session.exchange_upload(
            url, content_type, content_length, next_chunk, accept, max_body,
          )
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as error => raise error
    _ => raise ClientError::Io("HTTPS HTTP/2 streaming upload failed")
  }
  for (name, value) in response.headers {
    if @util.eq_ignore_case(name, "set-cookie") {
      self.store_cookie(url.host, value)
    }
  }
  response
}
