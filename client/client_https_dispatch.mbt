///|
fn Client::negotiated_eligible(
  self : Client,
  request : Request,
  url : Url,
) -> Bool {
  let jar_cookie = self.request_cookie_header(url).unwrap_or("")
  if url.scheme != "https" ||
    url.port < 1 ||
    url.port > 65535 ||
    self.timeout_ms <= 0 ||
    self.max_body_bytes < 0L ||
    self.max_body_bytes > 2147483647L ||
    verified_client_available(
      if self.tls_trust is CustomPemFile(_) {
        1
      } else {
        0
      },
      1,
    ) !=
    1 ||
    self.tls_trust is NoVerification ||
    self.tls_trust is CustomPemFile("") ||
    (self.connect_proxy is Some(_) && conditional_https_write(request)) ||
    !@http.valid_field_value(jar_cookie) ||
    (
      self.connect_proxy is None &&
      self.idle.get(origin_of(url)).unwrap_or([]).length() > 0
    ) ||
    !url.path.has_prefix("/") ||
    !(url.path + url.query).iter().all(c => c >= '!' && c <= '~') ||
    !client_dns_spelling(url.host) {
    return false
  }
  let shape = Ok(default_https_request_shape(request)) catch { _ => Err(()) }
  shape is Ok(_)
}

///|
async fn Client::send_negotiated(
  self : Client,
  request : Request,
  url : Url,
  allow_idle~ : Bool = true,
  initial_lease? : HttpsClientLease,
  pool_epoch? : Ref[Bool],
) -> Response raise ClientError {
  let mut owned = initial_lease
  defer (if owned is Some(lease) { lease.close() })
  let ca = match self.tls_trust {
    CustomPemFile(path) => path
    _ => ""
  }
  let key = (negotiated_origin_of(url), ca)
  let (verb, upload, accept, get_fields) = default_https_request_shape(request)
  let cookie = self.request_cookie_header(url)
  // A custom root file can change independently of
  // the Client options, so do not cache such a verified HTTP/2 lease.
  let h2_eligible = self.timeout_ms >= 3000 &&
    self.tls_trust is @tls.SystemRoot &&
    self.connect_proxy is None &&
    self.max_idle_per_host > 0 &&
    (verb is @http.Get || verb is @http.Head) &&
    cookie is None
  let epoch = pool_epoch.unwrap_or(self.h2_epoch.val)
  let mut used_idle = false
  let attempted_write = Ref(false)
  let response = @async.with_timeout(
    self.timeout_ms,
    async fn() {
      let mut cached = initial_lease
      if cached is None &&
        allow_idle &&
        h2_eligible &&
        self.h2_idle.get(key.0) is Some((trust, since, lease)) &&
        physical_equal(trust, self.h2_trust) {
        self.h2_idle.remove(key.0)
        owned = Some(lease)
        let ready = if h2_idle_fresh(since, lease.opened_at, @async.now()) {
          @async.with_timeout((self.timeout_ms / 4).max(1).min(250), () => {
            match lease.h2_session {
              Some(session) => session.probe(lease)
              None => false
            }
          }) catch {
            _ => false
          }
        } else {
          false
        }
        if @async.is_being_cancelled() {
          @async.pause()
        }
        if ready {
          cached = Some(lease)
        } else {
          lease.close()
          owned = None
        }
      }
      if cached is None && allow_idle && self.connect_proxy is None {
        cached = self.negotiated_idle.get(key).bind(list => list.pop())
        // Before a buffered mutation, retire a direct H1 idle lease whose
        // socket already has queued data or EOF. This observation consumes
        // no bytes and does not predict a later close. Unavailable (-1)
        // and quiet (1) keep the existing path; never replay a request.
        if verb is (@http.Post | @http.Put | @http.Patch | @http.Delete) {
          while cached is Some(lease) && lease.direct_h1_socket_state() == 0 {
            lease.close()
            cached = self.negotiated_idle.get(key).bind(list => list.pop())
          }
        }
        used_idle = cached is Some(_)
      }
      let lease = match cached {
        Some(lease) => lease
        None =>
          try {
            match self.connect_proxy {
              Some(proxy) => {
                let raw = connect_http_forward_peer(
                  proxy.authority,
                  self.timeout_ms,
                  fallback_other_family=true,
                )
                HttpsClientLease::open(
                  raw,
                  url.host,
                  ca,
                  tunnel=url,
                  proxy_authorization?=self.proxy_auth,
                )
              }
              None => {
                let raw = @server.TcpTransport::connect_host(
                  url.host,
                  port=url.port.to_uint16(),
                  timeout_ms=self.timeout_ms,
                ) catch {
                  @server.TcpConnectError::Timeout => raise ClientError::Timeout
                  _ =>
                    raise ClientError::Connect("cannot connect to HTTPS origin")
                }
                HttpsClientLease::open_direct(raw, url.host, ca)
              }
            }
          } catch {
            ClientError::_ as err => raise err
            _ => raise ClientError::Connect("HTTPS TLS negotiation failed")
          }
      }
      owned = Some(lease)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      match lease.protocol {
        H1 => {
          let headers = @http.Headers::new()
          headers.add("Host", url.authority)
          headers.add("Accept-Encoding", "identity")
          if cookie is Some(value) {
            headers.add("Cookie", value)
          }
          if accept is Some(value) {
            headers.add("Accept", value)
          }
          for (name, value) in get_fields {
            headers.add(name, value)
          }
          if upload is Some((body, content_type)) {
            headers.add("Content-Type", content_type)
            headers.add("Content-Length", body.length().to_string())
          }
          let (result, reusable) = https_client_h1_exchange(
            verb,
            url,
            headers,
            bytes => lease.write(bytes, attempted_write~),
            limit => lease.read(limit),
            self.max_body_bytes.to_int(),
            body=request.body,
          ) catch {
            HttpForwardExchangeError::Decode(
              Delivery(BodyLimitExceeded(limit~, ..)),
            ) => raise ClientError::BodyTooLarge(limit)
            HttpForwardExchangeError::EofBodyLimit(limit) =>
              raise ClientError::BodyTooLarge(limit.to_int64())
            _ => raise ClientError::Io("HTTPS HTTP/1 exchange failed")
          }
          if @async.is_being_cancelled() {
            @async.pause()
          }
          let fields = []
          result.head.headers.each((name, value) => {
            fields.push((@util.to_lower(name), value))
          })
          if reusable &&
            physical_equal(epoch, self.h2_epoch.val) &&
            self.max_idle_per_host > 0 &&
            self.connect_proxy is None {
            let list = self.negotiated_idle.get_or_init(key, () => [])
            if self.idle_count_for_origin(url) < self.max_idle_per_host {
              list.push(lease)
              owned = None
            }
          }
          {
            status: result.head.status,
            headers: fields,
            body: result.body,
            url: url.to_string(),
          }
        }
        H2 => {
          // Every nonempty buffered write on this non-mux path needs the
          // flow-credit owner, even when only the cookie size prevents pooling.
          if upload is Some((body, _)) && !body.is_empty() {
            owned = None
            return exchange_private_h2_buffered_write(
              lease,
              url,
              verb,
              upload,
              accept,
              cookie,
              get_fields,
              self.max_body_bytes.to_int(),
              serial_admission=self.max_idle_per_host != 0 &&
                self.connect_proxy is None,
            )
          }
          let session = if h2_eligible {
            if lease.h2_session is None {
              lease.h2_session = Some(H2Sequential::new())
            }
            lease.h2_session
          } else {
            None
          }
          let stream_id = match session {
            Some(owner) => owner.next_stream
            None => 1
          }
          let decoder = match session {
            Some(owner) => owner.decoder
            None => @http2.Decoder::new()
          }
          let over_limit = Ref(false)
          let result = http2_read_once(
            verb,
            url,
            write=bytes => lease.write(bytes),
            read=limit => lease.read(limit),
            max_body_bytes=if verb is @http.Head {
              0
            } else {
              self.max_body_bytes.to_int()
            },
            timeout_ms=self.timeout_ms,
            receive_window=h2_once_large_window,
            verified_https=true,
            accept~,
            replenish_response_credit=true,
            upload~,
            identity_encoding=true,
            stored_cookie?=cookie,
            get_fields~,
            decoded_limit_hit=over_limit,
            session?,
            decode=(frames, verb, cap) => {
              decoder.decode_client_buffered_response_with_trailers(
                frames,
                stream_id~,
                verb~,
                max_frames=h2_buffered_frame_budget(cap),
                max_body_bytes=cap,
              )
            },
          ) catch {
            Http2GetOnceError::Timeout => raise ClientError::Timeout
            Http2GetOnceError::BudgetExceeded if over_limit.val =>
              raise ClientError::BodyTooLarge(self.max_body_bytes)
            _ => raise ClientError::Io("HTTPS HTTP/2 exchange failed")
          }
          let response = result.response
          if @async.is_being_cancelled() {
            @async.pause()
          }
          let now = @async.now()
          if session is Some(_) {
            self.prune_h2_idle(now)
          }
          if session is Some(owner) &&
            h2_idle_fresh(now, lease.opened_at, now) &&
            owner.can_reuse() &&
            physical_equal(epoch, self.h2_epoch.val) &&
            !response.head.fields.any(f => {
              @util.eq_ignore_case(f.name, "set-cookie")
            }) &&
            self.request_cookie_header(url) is None &&
            self.h2_idle.length() < h2_idle_limit &&
            self.h2_idle.get(key.0) is None &&
            self.idle_count_for_origin(url) < self.max_idle_per_host {
            self.h2_idle[key.0] = (self.h2_trust, now, lease)
            owned = None
          }
          {
            status: response.head.status,
            headers: response.head.fields.map(f => (f.name, f.value)),
            body: response.body,
            url: url.to_string(),
          }
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::Io(_) if used_idle &&
      !attempted_write.val &&
      verb is (@http.Get | @http.Head | @http.Options) => {
      if owned is Some(lease) {
        lease.close()
      }
      owned = None
      return self.send_negotiated(request, url, allow_idle=false)
    }
    ClientError::_ as err => raise err
    _ => raise Io("HTTPS exchange failed")
  }
  for (name, value) in response.headers {
    if @util.eq_ignore_case(name, "set-cookie") {
      self.receive_cookie(url, value)
    }
  }
  response
}

///|
/// Use the ordinary H2 flow-control owner for one exchange, without
/// publishing the lease, changing the deadline, or retrying the write.
async fn exchange_private_h2_buffered_write(
  lease : HttpsClientLease,
  url : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  cookie : String?,
  fields : Array[(String, String)],
  max_body : Int32,
  serial_admission~ : Bool,
) -> Response raise ClientError {
  let session = H2MuxSession::open(lease) catch {
    MuxIssue(issue) => raise issue.client_error()
    MuxFrame(_) => raise Io("HTTPS HTTP/2 startup failed")
  }
  defer session.abort_session(MuxClosed)
  let fields = fields.copy()
  if cookie is Some(value) {
    fields.push(("cookie", value))
  }
  if serial_admission {
    validate_private_serial_h2_head(
      session.peer,
      url,
      verb,
      upload,
      accept,
      fields,
    )
    // The former one-shot encoder trimmed optional field whitespace. Keep
    // that behavior without changing the existing private/pooled encoders.
    for i, (name, value) in fields {
      fields[i] = (name, @http.trim_field_ows(value).to_owned())
    }
  }
  let response = session.exchange(
    url,
    verb,
    upload,
    accept,
    max_body,
    get_fields=fields,
  )
  if @async.is_being_cancelled() {
    @async.pause()
  }
  response
}

///|
/// Preserve old serial admission except the full-body initial-window check.
fn validate_private_serial_h2_head(
  peer : @http2.ClientPeerSettings,
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  fields : Array[(String, String)],
) -> Unit raise ClientError {
  guard @http.normalize_host(origin.authority) is Some(_) else {
    raise Io("HTTPS HTTP/2 exchange failed")
  }
  let (head, _) = mux_request_fields(origin, verb, upload, accept, fields) catch {
    _ => raise Io("HTTPS HTTP/2 exchange failed")
  }
  let size = head.fold(
    (n, field) => {
      n +
      32 +
      @utf8.encode(field.name).length() +
      @utf8.encode(field.value).length()
    },
    init=0,
  )
  validate_h2_once_peer(peer, size, 0) catch {
    _ => raise Io("HTTPS HTTP/2 exchange failed")
  }
}

///|
fn Client::idle_count_for_origin(self : Client, url : Url) -> Int32 {
  let negotiated = negotiated_origin_of(url)
  let mut count = self.idle.get(origin_of(url)).unwrap_or([]).length() +
    (if self.h2_idle.get(negotiated) is Some(_) { 1 } else { 0 })
  for key, leases in self.negotiated_idle {
    if key.0 == negotiated {
      count += leases.length()
    }
  }
  count
}

///|
test "IP origins and explicit unverified trust keep the legacy Client path" {
  let req = Request::new(verb="GET", url="https://catalog.example/")
  let client = Client::new()
  assert_false(
    client.negotiated_eligible(req, Url::parse("https://127.0.0.1/")),
  )
  assert_false(client.negotiated_eligible(req, Url::parse("https://[::1]/")))
  assert_false(
    client.tls_no_verify().negotiated_eligible(req, Url::parse(req.url)),
  )
}

///|
test "default POST candidate keeps existing bounded request shape" {
  let client = Client::new()
  let url = Url::parse("https://catalog.example/books")
  let request = Request::new(verb="POST", url="https://catalog.example/books").header(
    "Content-Type", "application/json",
  )
  assert_true(default_https_request_shape(request) is (Post, Some(_), None, []))
  let oversized = { ..request, body: Bytes::make(32769, b'x'), }
  assert_false(client.negotiated_eligible(oversized, url))
  let duplicate = request.header("content-type", "text/plain").body(b"{}")
  assert_false(client.negotiated_eligible(duplicate, url))
}

///|
async test "configured CONNECT fails unsupported requests instead of going direct" {
  let client = Client::new().https_connect_proxy(
    HttpForwardProxy::parse("http://127.0.0.1:1"),
  )
  for
    request in [
      Request::new(verb="GET", url="http://localhost/catalog"),
      Request::new(verb="PATCH", url="https://localhost/catalog").header(
        "Content-Type", "application/json",
      ),
      Request::new(verb="DELETE", url="https://localhost/catalog").body(b"{}"),
      Request::new(verb="GET", url="https://localhost/catalog").header(
        "X-Example", "catalog",
      ),
    ] {
    let result = Ok(client.send(request)) catch { err => Err(err) }
    assert_true(
      result
      is Err(
        ClientError::Io("request is outside the configured HTTPS CONNECT scope"),
      ),
    )
  }
}

///|
let h2_idle_limit : Int32 = 16

///|
fn Client::prune_h2_idle(self : Client, now : Int64) -> Unit {
  let expired = []
  for origin, (_, since, lease) in self.h2_idle {
    if !h2_idle_fresh(since, lease.opened_at, now) {
      expired.push(origin)
      lease.close()
    }
  }
  for origin in expired {
    self.h2_idle.remove(origin)
  }
}

///|
fn h2_idle_fresh(since : Int64, opened : Int64, now : Int64) -> Bool {
  // A clock rollback discards the lease instead of extending its lifetime.
  opened >= 0L &&
  since >= opened &&
  now >= since &&
  now - since < 30_000L &&
  now - opened < 120_000L
}

///|
test "held idle H2 reuse age is bounded and clock rollback expires it" {
  assert_true(h2_idle_fresh(10L, 0L, 30_009L))
  assert_false(h2_idle_fresh(10L, 0L, 30_010L))
  assert_false(h2_idle_fresh(10L, 0L, 9L))
  assert_false(h2_idle_fresh(119_999L, 0L, 120_000L))
}

///|
/// Admit bounded GET/HEAD metadata, including language plus entity tag
/// or ETag plus HTTP-date. Byte range plus strong tag remains GET-only.
fn default_https_request_shape(
  request : Request,
) -> (@http.Method, (Bytes, String)?, String?, Array[(String, String)]) raise ClientError {
  if conditional_https_write(request) {
    return default_https_conditional_write_shape(request)
  }
  if !request.headers.any(pair => {
      @util.eq_ignore_case(pair.0, "x-request-id") ||
      @util.eq_ignore_case(pair.0, "authorization") ||
      @util.eq_ignore_case(pair.0, "traceparent")
    }) {
    return default_https_shape_without_metadata(request)
  }
  let headers = []
  let mut id = None
  let mut bearer = None
  let mut traceparent = None
  for (name, value) in request.headers {
    if @util.eq_ignore_case(name, "x-request-id") {
      guard id is None && default_https_valid_request_id(value) else {
        raise Io("default negotiated HTTPS accepts one bounded X-Request-Id")
      }
      id = Some(value)
    } else if @util.eq_ignore_case(name, "authorization") {
      guard bearer is None && valid_client_bearer_authorization(value) else {
        raise Io(
          "default negotiated HTTPS accepts one bounded bearer Authorization",
        )
      }
      bearer = Some(value)
    } else if @util.eq_ignore_case(name, "traceparent") {
      guard traceparent is None &&
        (request.verb == "GET" || request.verb == "HEAD") &&
        default_https_valid_traceparent(value) else {
        raise Io(
          "default negotiated HTTPS accepts one canonical traceparent on GET or HEAD",
        )
      }
      traceparent = Some(value)
    } else {
      headers.push((name, value))
    }
  }
  let (verb, upload, accept, fields) = default_https_shape_without_metadata({
    ..request,
    headers,
  })
  if id is Some(value) {
    fields.push(("x-request-id", value))
  }
  if bearer is Some(value) {
    fields.push(("authorization", value))
  }
  if traceparent is Some(value) {
    fields.push(("traceparent", value))
  }
  (verb, upload, accept, fields)
}

///|
/// Accept only the canonical version-00 subset emitted by observe.Trace.
fn default_https_valid_traceparent(value : String) -> Bool {
  value.length() == 55 &&
  value.iter().all(c => c >= '!' && c <= '~') &&
  value.has_prefix("00-") &&
  value[35:36] == "-" &&
  value[52:53] == "-" &&
  (value[53:55] == "00" || value[53:55] == "01") &&
  traceparent_nonzero_lower_hex(value[3:35]) &&
  traceparent_nonzero_lower_hex(value[36:52])
}

///|
fn traceparent_nonzero_lower_hex(value : StringView) -> Bool {
  value.iter().all(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) &&
  value.iter().any(c => c != '0')
}

///|
fn valid_client_bearer_authorization(value : String) -> Bool {
  value.length() > 7 &&
  @util.eq_ignore_case(value[:7], "Bearer ") &&
  valid_client_bearer_token(value[7:])
}

///|
/// Match middleware.request_id's bounded caller-id grammar.
fn default_https_valid_request_id(id : String) -> Bool {
  !id.is_empty() &&
  id.length() <= 128 &&
  id
  .iter()
  .all(c => {
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '-' ||
    c == '_' ||
    c == '.'
  })
}

///|
fn conditional_https_write(request : Request) -> Bool {
  (request.verb == "PUT" || request.verb == "PATCH") &&
  request.headers.any(pair => @util.eq_ignore_case(pair.0, "if-match"))
}

///|
fn default_https_conditional_write_shape(
  request : Request,
) -> (@http.Method, (Bytes, String)?, String?, Array[(String, String)]) raise ClientError {
  let headers = []
  let mut precondition = None
  let mut id = None
  for (name, value) in request.headers {
    if @util.eq_ignore_case(name, "if-match") {
      guard precondition is None &&
        !value.has_prefix("W/") &&
        default_http_entity_tag(value) else {
        raise Io("conditional HTTPS update requires one strong If-Match tag")
      }
      precondition = Some(value)
    } else if @util.eq_ignore_case(name, "x-request-id") {
      guard id is None && default_https_valid_request_id(value) else {
        raise Io("default negotiated HTTPS accepts one bounded X-Request-Id")
      }
      id = Some(value)
    } else {
      headers.push((name, value))
    }
  }
  guard precondition is Some(tag) else {
    raise Io("conditional HTTPS update requires one strong If-Match tag")
  }
  let (verb, upload, accept, _) = default_https_shape_without_metadata({
    ..request,
    headers,
  })
  let fields = [("if-match", tag)]
  if id is Some(value) {
    fields.push(("x-request-id", value))
  }
  (verb, upload, accept, fields)
}

///|
fn default_https_shape_without_metadata(
  request : Request,
) -> (@http.Method, (Bytes, String)?, String?, Array[(String, String)]) raise ClientError {
  if request.verb == "OPTIONS" {
    guard request.body.is_empty() && request.headers.is_empty() else {
      raise Io("default negotiated OPTIONS requires no body or caller headers")
    }
    return (@http.Options, None, None, [])
  }
  if request.verb == "PUT" || request.verb == "PATCH" {
    // Reuse the bounded upload shape without widening explicit one-shot
    // POST admission. Retain the original method on the negotiated path.
    guard !request.body.is_empty() else {
      raise Io("default negotiated PUT or PATCH requires a buffered body")
    }
    let (_, upload, accept) = https2_request_shape({ ..request, verb: "POST", })
    let verb = if request.verb == "PUT" { @http.Put } else { @http.Patch }
    return (verb, upload, accept, [])
  }
  if request.verb == "DELETE" {
    guard request.body.is_empty() else {
      raise Io("default negotiated DELETE requires no body")
    }
    let (_, _, accept) = https2_request_shape({ ..request, verb: "GET", })
    return (@http.Delete, None, accept, [])
  }
  if request.verb == "POST" && request.body.is_empty() {
    // No representation is uploaded. Use explicit zero framing, not an
    // invented media type. A caller-supplied Content-Type keeps the existing
    // buffered POST validation below.
    match request.headers {
      [] => return (@http.Post, None, None, [("content-length", "0")])
      [(name, value)] if @util.eq_ignore_case(name, "accept") &&
        https2_valid_accept(value) =>
        return (@http.Post, None, Some(value), [("content-length", "0")])
      _ => ()
    }
  }
  let get_fields = []
  let remaining = []
  for (name, value) in request.headers {
    let supported = if @util.eq_ignore_case(name, "if-none-match") {
      Some(("if-none-match", default_http_entity_tag(value)))
    } else if @util.eq_ignore_case(name, "if-modified-since") {
      Some(("if-modified-since", default_http_date(value)))
    } else if @util.eq_ignore_case(name, "range") {
      Some(("range", default_http_byte_range(value)))
    } else if @util.eq_ignore_case(name, "if-range") {
      Some(
        ("if-range", !value.has_prefix("W/") && default_http_entity_tag(value)),
      )
    } else if @util.eq_ignore_case(name, "accept-language") {
      Some(("accept-language", default_http_language_tag(value)))
    } else {
      None
    }
    if supported is Some((field, valid)) {
      let validator = field == "if-none-match" || field == "if-modified-since"
      let supports_verb = request.verb == "GET" ||
        (request.verb == "HEAD" && (validator || field == "accept-language"))
      let compatible = match get_fields {
        [] => true
        [("accept-language", _)] => field == "if-none-match"
        [("if-none-match", _)] =>
          field == "accept-language" || field == "if-modified-since"
        [("if-modified-since", _)] => field == "if-none-match"
        [("range", _)] => field == "if-range"
        [("if-range", _)] => field == "range"
        _ => false
      }
      guard compatible && supports_verb && request.body.is_empty() && valid else {
        raise Io(
          "default negotiated HTTPS requires bounded ETag/date/language metadata for GET or HEAD, with byte ranges and strong If-Range restricted to GET",
        )
      }
      get_fields.push((field, value))
    } else {
      remaining.push((name, value))
    }
  }
  guard !(get_fields is [("if-range", _)]) else {
    raise Io("default negotiated If-Range requires a byte range")
  }
  let (verb, upload, accept) = https2_request_shape({
    ..request,
    headers: remaining,
  })
  (verb, upload, accept, get_fields)
}

///|
/// Use the canonical 29-byte HTTP-date spelling for the negotiated shape.
fn default_http_date(value : String) -> Bool {
  guard value.length() == 29 else { return false }
  match @http.parse_http_date(value[:]) {
    Some(timestamp) => @http.format_http_date(timestamp) == value
    None => false
  }
}

///|
test "default date revalidation validates individual or paired cache validators" {
  let date = "Tue, 15 Dec 2026 10:00:00 GMT"
  let get = Request::new(verb="GET", url="https://catalog.example/books")
  let dated = get.header("iF-mOdIfIeD-sInCe", date)
  assert_true(
    default_https_request_shape(dated)
    is (Get, None, None, [("if-modified-since", _)]),
  )
  let head = Request::new(verb="HEAD", url=get.url).header(
    "If-Modified-Since", date,
  )
  assert_true(
    default_https_request_shape(head)
    is (Head, None, None, [("if-modified-since", _)]),
  )
  for request in [dated, head] {
    let explicit = Ok(https2_request_shape(request)) catch { _ => Err(()) }
    assert_true(explicit is Err(_))
  }
  for
    rejected in [
      get.header("If-Modified-Since", "Mon, 15 Dec 2026 10:00:00 GMT"),
      get.header("If-Modified-Since", "Tue Dec 15 10:00:00 2026"),
      dated.header("If-Modified-Since", date),
      head.header("If-Modified-Since", date),
    ] {
    let result = Ok(default_https_request_shape(rejected)) catch {
      _ => Err(())
    }
    assert_true(result is Err(_))
  }
}

///|
/// Admit one bounded tag-shaped preference, not a wildcard or weighted list.
/// The origin determines whether it recognizes the exact supplied tag.
fn default_http_language_tag(value : String) -> Bool {
  guard !value.is_empty() && value.length() <= 35 else { return false }
  let mut first = true
  let mut length = 0
  for c in value.iter() {
    if c == '-' {
      guard length > 0 else { return false }
      first = false
      length = 0
    } else {
      let letter = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
      guard length < 8 && (letter || (!first && c >= '0' && c <= '9')) else {
        return false
      }
      length += 1
    }
  }
  length > 0
}

///|
test "default negotiated GET accepts a bounded single language preference" {
  for value in ["fr", "fr-CA", "zh-Hant-TW", "es-419"] {
    assert_true(default_http_language_tag(value))
  }
  for
    value in [
      "*", "fr, en", "fr;q=0.8", "fr-", "-fr", "fr--CA", "français", "123", "en-abcdefghi",
    ] {
    assert_false(default_http_language_tag(value))
  }
}

///|
test "default GET combines language and an entity tag" {
  let get = Request::new(verb="GET", url="https://catalog.example/books")
  let french = get.header("Accept-Language", "fr-CA")
  let tagged = get.header("If-None-Match", "\"fr-1\"")
  assert_true(
    default_https_request_shape(french.header("If-None-Match", "\"fr-1\""))
    is (Get, None, None, [("accept-language", _), ("if-none-match", _)]),
  )
  let pair = tagged.header("Accept-Language", "fr-CA")
  assert_true(
    default_https_request_shape(pair)
    is (Get, None, None, [("if-none-match", _), ("accept-language", _)]),
  )
  for
    rejected in [
      pair.header("Accept-Language", "en"),
      pair.header("Range", "bytes=0-1"),
      french.header("If-Modified-Since", "Tue, 15 Dec 2026 10:00:00 GMT"),
    ] {
    let result = Ok(default_https_request_shape(rejected)) catch {
      _ => Err(())
    }
    assert_true(result is Err(_))
  }
}

///|
/// Accept one closed, open-ended, or positive suffix byte range with at most
/// 18 digits per supplied bound.
fn default_http_byte_range(value : String) -> Bool {
  // Range units are case-insensitive (RFC 9110 §14.1); preserve the
  // caller's spelling on the wire and keep the rest of this shape bounded.
  guard value.length() >= 6 &&
    value.length() <= 43 &&
    @http.ascii_eq_ignore_case(value[:6], "bytes=") else {
    return false
  }
  let mut left = 0L
  let mut right = 0L
  let mut digits = 0
  let mut after_dash = false
  let mut suffix = false
  for c in value[6:].iter() {
    if c == '-' && !after_dash {
      suffix = digits == 0
      after_dash = true
      digits = 0
    } else {
      guard c >= '0' && c <= '9' && digits < 18 else { return false }
      let next = (c.to_int() - '0'.to_int()).to_int64()
      digits += 1
      if after_dash {
        right = right * 10L + next
      } else {
        left = left * 10L + next
      }
    }
  }
  after_dash &&
  (if suffix { digits > 0 && right > 0L } else { digits == 0 || left <= right })
}

///|
test "default negotiated range allows bounded open ends and positive suffixes" {
  for
    valid in [
      "bytes=0-", "bytes=4-", "bytes=999999999999999999-", "bytes=2-4", "bytes=-4",
      "bytes=-1", "bytes=-999999999999999999", "bYtEs=2-4", "BYTES=4-", "Bytes=-4",
    ] {
    assert_true(default_http_byte_range(valid))
  }
  for
    unsupported in [
      "bytes=-", "bytes=-0", "bytes=-000", "bytes=-1000000000000000000", "bytes=4",
      "bytes=4-2", "bytes=0-1,4-", "bytes=-4,0-1", "bytes=1000000000000000000-",
      "Items=0-1", "bytes =0-1", "BYTES=-0", "BYTES=-4,0-1",
    ] {
    assert_false(default_http_byte_range(unsupported))
  }
}

///|
/// One ASCII entity tag (possibly weak), not a tag list or wildcard.
fn default_http_entity_tag(value : String) -> Bool {
  let start = if value.has_prefix("W/") { 2 } else { 0 }
  let end = value.length() - 1
  value.length() <= 256 &&
  end > start &&
  value[start] == '"' &&
  value[end] == '"' &&
  value[start + 1:end].iter().all(c => c == '!' || (c >= '#' && c <= '~'))
}

///|
test "default conditional shape keeps explicit HTTPS/2 request limits" {
  let plain = Request::new(verb="GET", url="https://catalog.example/books")
  let weak = plain.header("iF-nOnE-mAtCh", "W/\"books-v1\"")
  assert_true(
    default_https_request_shape(weak)
    is (Get, None, None, [("if-none-match", _)]),
  )
  let explicit = Ok(https2_request_shape(weak)) catch { _ => Err(()) }
  assert_true(explicit is Err(_))
  let head = Request::new(verb="HEAD", url="https://catalog.example/books")
  let conditional_head = head.header("If-None-Match", "\"books-v1\"")
  assert_true(
    default_https_request_shape(conditional_head)
    is (Head, None, None, [("if-none-match", _)]),
  )
  let explicit_head = Ok(https2_request_shape(conditional_head)) catch {
    _ => Err(())
  }
  assert_true(explicit_head is Err(_))
  for
    rejected in [
      plain.header("If-None-Match", "*"),
      plain.header("If-None-Match", "\"books-v1\", \"books-v2\""),
      weak.header("If-None-Match", "\"books-v2\""),
      head.header("Range", "bytes=0-1"),
      head.header("Accept-Language", "fr-CA, en"),
      head.header("If-None-Match", "*"),
    ] {
    let result = Ok(default_https_request_shape(rejected)) catch {
      _ => Err(())
    }
    assert_true(result is Err(_))
  }
}

///|
test "default range GET requires a matching request shape for If-Range" {
  let get = Request::new(verb="GET", url="https://catalog.example/books")
  let range = get.header("Range", "bytes=4-")
  let tagged = get.header("If-Range", "\"current\"")
  assert_true(
    default_https_request_shape(range.header("If-Range", "\"current\""))
    is (Get, None, None, [("range", _), ("if-range", _)]),
  )
  let pair = tagged.header("Range", "bytes=4-")
  assert_true(
    default_https_request_shape(pair)
    is (Get, None, None, [("if-range", _), ("range", _)]),
  )
  let explicit = Ok(https2_request_shape(pair)) catch { _ => Err(()) }
  assert_true(explicit is Err(_))
  for
    rejected in [
      tagged,
      range.header("If-Range", "W/\"current\""),
      range.header("If-Range", "Tue, 15 Dec 2026 10:00:00 GMT"),
      pair.header("If-Range", "\"older\""),
      pair.header("If-None-Match", "\"current\""),
      { ..pair, verb: "HEAD", },
    ] {
    let result = Ok(default_https_request_shape(rejected)) catch {
      _ => Err(())
    }
    assert_true(result is Err(_))
  }
}

///|
test "default empty POST shape frames zero bytes without inferring a media type" {
  let empty = Request::new(
    verb="POST",
    url="https://catalog.example/exports/7/start",
  )
  assert_true(
    default_https_request_shape(empty)
    is (Post, None, None, [("content-length", "0")]),
  )
  assert_true(
    default_https_request_shape(empty.header("Accept", "text/plain"))
    is (Post, None, Some("text/plain"), [("content-length", "0")]),
  )
  let explicit = Ok(https2_request_shape(empty)) catch { _ => Err(()) }
  assert_true(explicit is Err(_))
  for
    rejected in [
      empty.body(b"x"),
      empty.header("X-Other", "value"),
      empty.header("Content-Length", "0"),
      empty.header("Accept", "text/plain").header("Accept", "text/plain"),
    ] {
    let shape = Ok(default_https_request_shape(rejected)) catch { _ => Err(()) }
    assert_true(shape is Err(_))
  }
  let client = Client::new().https_connect_proxy(
    HttpForwardProxy::parse("http://127.0.0.1:1"),
  )
  let direct = Client::new()
  let url = Url::parse(empty.url)
  assert_eq(
    client.negotiated_eligible(empty, url),
    direct.negotiated_eligible(empty, url),
  )
}

///|
test "default negotiated request ID leaves the existing shape and explicit path bounded" {
  let get = Request::new(verb="GET", url="https://catalog.test/")
  let id = get.header("X-Request-Id", "catalog-ops.42_A")
  assert_true(
    default_https_request_shape(id) is (Get, None, None, [("x-request-id", _)]),
  )
  assert_true((Ok(https2_request_shape(id)) catch { _ => Err(()) }) is Err(_))
  for
    rejected in [
      id.header("x-request-id", "second"),
      get.header("X-Request-Id", ""),
      get.header("X-Request-Id", "two words"),
      id.header("X-Other", "value"),
    ] {
    assert_true(
      (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}

///|
test "default negotiated bearer admission is bounded and separate from proxy credentials" {
  let get = Request::new(verb="GET", url="https://catalog.test/books")
  let bearer = get.header("aUtHoRiZaTiOn", "Bearer fixture.origin_42~==")
  assert_true(
    default_https_request_shape(bearer)
    is (Get, None, None, [("authorization", _)]),
  )
  assert_true(
    (Ok(https2_request_shape(bearer)) catch { _ => Err(()) }) is Err(_),
  )
  for
    rejected in [
      bearer.header("authorization", "Bearer another"),
      get.header("Authorization", "Basic Zml4dHVyZQ=="),
      get.header("Authorization", "Bearer "),
      get.header("Authorization", "Bearer fixture token"),
      bearer.header("Proxy-Authorization", "Basic Zml4dHVyZQ=="),
    ] {
    assert_true(
      (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
      is Err(_),
    )
  }
  assert_true(valid_client_bearer_token("x".repeat(4096)[:]))
  assert_false(valid_client_bearer_token("x".repeat(4097)[:]))
}

///|
test "default negotiated GET and HEAD carry canonical traceparent" {
  let origin = "https://catalog.example/report"
  let sampled = "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"
  let unsampled = "00-0123456789abcdef0123456789abcdef-0123456789abcdef-00"
  let get = Request::new(verb="GET", url=origin).header("TrAcEpArEnT", sampled)
  let head = Request::new(verb="HEAD", url=origin).header(
    "traceparent", unsampled,
  )
  let (get_verb, _, _, get_fields) = default_https_request_shape(get)
  let (head_verb, _, _, head_fields) = default_https_request_shape(head)
  assert_true(get_verb is @http.Get)
  assert_true(head_verb is @http.Head)
  assert_eq(get_fields, [("traceparent", sampled)])
  assert_eq(head_fields, [("traceparent", unsampled)])
}

///|
test "default negotiated conditional update requires one strong If-Match" {
  let put = Request::new(verb="PUT", url="https://localhost/catalog")
    .header("Content-Type", "application/json")
    .body(b"{}")
  let request = put.header("iF-MaTcH", "\"edition-2\"")
  assert_true(
    default_https_request_shape(request)
    is (Put, Some(_), None, [("if-match", "\"edition-2\"")]),
  )
  assert_true(
    default_https_request_shape({ ..request, verb: "PATCH", })
    is (Patch, Some(_), None, [("if-match", "\"edition-2\"")]),
  )
  for
    unsupported in [
      put.header("If-Match", "W/\"edition-2\""),
      request.header("If-Match", "\"edition-3\""),
      request.header("Authorization", "Bearer fixture"),
      request.header(
        "Traceparent", "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01",
      ),
    ] {
    let shape = Ok(default_https_request_shape(unsupported)) catch {
      _ => Err(())
    }
    assert_true(shape is Err(_))
  }
}

///|
test "default negotiated conditional update admits a bounded request ID" {
  let put = Request::new(verb="PUT", url="https://localhost/catalog")
    .header("Content-Type", "application/json")
    .body(b"{}")
  let id = "catalog-ops.42_A"
  let request = put
    .header("iF-MaTcH", "\"edition-2\"")
    .header("X-Request-Id", id)
  let patch = { ..put, verb: "PATCH", }
    .header("x-ReQuEsT-iD", id)
    .header("If-Match", "\"edition-2\"")
  for update in [request, patch] {
    let (verb, upload, accept, fields) = default_https_request_shape(update)
    assert_eq(verb, if update.verb == "PUT" { @http.Put } else { @http.Patch })
    assert_true(upload is Some(_))
    assert_eq(accept, None)
    assert_eq(fields, [("if-match", "\"edition-2\""), ("x-request-id", id)])
  }
  for
    unsupported in [
      request.header("x-request-id", id),
      put.header("If-Match", "\"edition-2\"").header("X-Request-Id", ""),
      put
      .header("If-Match", "\"edition-2\"")
      .header("X-Request-Id", "catalog order"),
      put
      .header("If-Match", "\"edition-2\"")
      .header("X-Request-Id", String::make(129, 'x')),
      request.header("Authorization", "Bearer fixture"),
    ] {
    let shape = Ok(default_https_request_shape(unsupported)) catch {
      _ => Err(())
    }
    assert_true(shape is Err(_))
  }
}
