///|
/// Stream a POST, PUT, or PATCH of known nonnegative Content-Length.
/// Explicit http:// uses cleartext HTTP/1.1, directly or via a configured
/// HTTP forward proxy; use it only on a trusted network.
/// HTTPS always verifies the origin.
/// For HTTPS, ALPN selects HTTP/1.1 or HTTP/2 before the first producer call. The Request must have an empty buffered body and may carry
/// one bounded Accept field. A zero length never invokes the producer. Supply nonempty chunks of at most 16 KiB; no EOF
/// pull is made after the declared length. The cooperative Client deadline covers the
/// whole exchange. HTTP/1.1 accepts fixed-length, chunked, bodyless, and
/// close-delimited replies.
/// Completed responses update the ordinary host cookie jar.
///
/// An explicitly configured HTTPS CONNECT proxy is used without direct
/// fallback; proxy credentials are sent only in CONNECT. Eligible direct
/// HTTP/2 uploads can temporarily own an idle pooled session; other requests
/// cannot borrow it during upload. H1 and CONNECT connections are retired.
/// Forward-proxied connections also retire, with no direct fallback.
/// No redirects or retries are used; the producer is never
/// replayed. When the response head is decoded, further pulls stop and a
/// pending producer is cooperatively cancelled. An ordered TLS write retry
/// can delay response observation; submitted bytes may still reach the peer.
pub async fn Client::send_upload(
  self : Client,
  request : Request,
  content_type~ : String,
  content_length~ : Int64,
  next_chunk~ : async () -> Bytes?,
) -> Response raise ClientError {
  let url = Url::parse(request.url)
  let verb = match request.verb {
    "POST" => @http.Post
    "PUT" => @http.Put
    "PATCH" => @http.Patch
    _ => raise ClientError::Io("unsupported negotiated upload method")
  }
  let target_bytes = url.path.length() +
    (if url.query.is_empty() { 0 } else { 1 + url.query.length() })
  let endpoint_ok = if url.scheme == "http" {
    self.connect_proxy is None &&
    self.timeout_ms > 0 &&
    self.max_body_bytes >= 0L &&
    self.max_body_bytes <= 2147483647L &&
    url.port > 0 &&
    url.port <= 65535 &&
    @http.normalize_host(url.authority) is Some(_) &&
    url.path.has_prefix("/") &&
    (url.path + url.query).iter().all(c => c >= '!' && c <= '~') &&
    mux_cookie_eligible(self.cookie_header(url.host, url.scheme))
  } else {
    self.mux_transport_ok(
      url,
      allow_jar=true,
      allow_connect=true,
      require_idle=false,
    )
  }
  guard target_bytes <= 8192 &&
    url.authority.length() <= 1024 &&
    request.body.is_empty() &&
    endpoint_ok &&
    content_length >= 0L &&
    h2_upload_valid_content_type(content_type) else {
    raise ClientError::Io("invalid negotiated upload request")
  }
  let accept = h2_upload_accept(request)
  let ca_file = match self.tls_trust {
    @tls.CustomPemFile(path) => path
    _ => ""
  }
  let timeout_ms = self.timeout_ms
  let max_body_bytes = self.max_body_bytes.to_int()
  let epoch = self.h2_epoch.val
  let response = @async.with_timeout(
    timeout_ms,
    () => {
      let mut remaining = content_length
      let pull = async fn() {
        if remaining == 0L {
          return None
        }
        guard next_chunk() is Some(bytes) &&
          !bytes.is_empty() &&
          bytes.length() <= 16384 &&
          bytes.length().to_int64() <= remaining else {
          raise ClientError::Io("upload producer returned an invalid chunk")
        }
        remaining -= bytes.length().to_int64()
        Some(bytes)
      }
      if url.scheme == "http" {
        let route = match self.forward_proxy {
          Some(proxy) => Some(proxy.plan(url.to_string()))
          None => None
        }
        let cookie = self.upload_cookie(url)
        let head = h1_upload_head(
          url,
          verb,
          content_type,
          content_length,
          accept,
          cookie,
          forward?=route.map(route => (route, self.proxy_auth)),
        )
        let raw = match route {
          Some(proxy_route) =>
            connect_http_forward_tcp(proxy_route.proxy_authority, timeout_ms)
          None => connect_plain_upload(url, timeout_ms)
        }
        defer @server.Transport::close(raw)
        let result = with_h1_raw_lanes(
          raw,
          limit => @server.Transport::read_some(raw, max_len=limit),
          pull,
          (lanes, stop_producer) => {
            h1_plain_upload_drive(
              lanes, head, content_length, max_body_bytes, stop_producer,
            )
          },
        )
        if route is Some(_) && result.head.status == 407 {
          raise ClientError::Connect("HTTP proxy requires authentication (407)")
        }
        return h1_upload_response(url, result)
      }
      if self.mux_transport_ok(url, allow_jar=true) {
        let key = origin_of(url) +
          "|" +
          self.mux_trust_key().unwrap_or("system")
        if self.checkout_h2_upload(key, epoch) is Some(entry) {
          let mut returned = false
          defer (if !returned { entry.session.abort_session(MuxClosed) })
          let live = @async.with_timeout(
            (timeout_ms / 4).max(1).min(250),
            () => entry.session.probe(),
            error=ClientError::Timeout,
          ) catch {
            _ => false
          }
          if @async.is_being_cancelled() {
            @async.pause()
          }
          if live && entry.session.usable() {
            let cookie = self.upload_cookie(url)
            let response = entry.session.exchange_upload(
              url,
              content_type,
              Some(content_length),
              pull,
              accept,
              max_body_bytes,
              cookie?,
              verb~,
            )
            returned = self.return_h2_upload(key, epoch, entry)
            return response
          }
        }
      }
      let (raw, tunnel, proxy_authorization) = match self.connect_proxy {
        Some(proxy) =>
          (
            connect_http_forward_tcp(proxy.authority, timeout_ms),
            Some(url),
            self.proxy_auth,
          )
        None =>
          (
            @server.TcpTransport::connect_host(
              url.host,
              port=url.port.to_uint16(),
              timeout_ms~,
            ),
            None,
            None,
          )
      }
      let lease = HttpsClientLease::open(
        raw,
        url.host,
        ca_file,
        tunnel?,
        proxy_authorization?,
      )
      let mut handed_off = false
      defer (if !handed_off { lease.close() })
      let cookie = self.upload_cookie(url)
      match lease.protocol {
        H2 => {
          let session = H2MuxSession::open(lease)
          handed_off = true
          defer session.abort_session(MuxClosed)
          session.exchange_upload(
            url,
            content_type,
            Some(content_length),
            pull,
            accept,
            max_body_bytes,
            cookie?,
            verb~,
          )
        }
        H1 => {
          let head = h1_upload_head(
            url, verb, content_type, content_length, accept, cookie,
          )
          let result = with_h1_raw_lanes(raw, lease.read_wire, pull, (
            lanes,
            stop_producer,
          ) => {
            h1_pump_drive(
              lease.handle,
              lanes,
              head,
              content_length,
              max_body_bytes,
              stop_producer,
            )
          })
          h1_upload_response(url, result)
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as error => raise error
    HttpForwardResponseError::BodyLimitExceeded(limit~, ..)
    | HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise ClientError::BodyTooLarge(limit)
    HttpForwardExchangeError::EofBodyLimit(limit) =>
      raise ClientError::BodyTooLarge(limit.to_int64())
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise ClientError::Io("negotiated upload failed")
    }
  }
  for (name, value) in response.headers {
    if @util.eq_ignore_case(name, "set-cookie") {
      self.store_cookie(url.host, value)
    }
  }
  response
}

///|
fn Client::upload_cookie(self : Client, url : Url) -> String? raise ClientError {
  let cookie = self.cookie_header(url.host, url.scheme)
  guard mux_cookie_eligible(cookie) else {
    raise ClientError::Io("stored cookie exceeds the negotiated request shape")
  }
  cookie
}

///|
fn h1_upload_head(
  url : Url,
  verb : @http.Method,
  content_type : String,
  content_length : Int64,
  accept : String?,
  cookie : String?,
  forward? : (HttpForwardRoute, String?),
) -> Bytes raise ClientError {
  let head = @buffer.Buffer()
  let origin_target = if url.query.is_empty() {
    url.path
  } else {
    url.path + "?" + url.query
  }
  let (host, target, proxy_authorization) = match forward {
    Some((route, auth)) => (route.host, route.target, auth)
    None => (url.authority, origin_target, None)
  }
  let fields = @http.Headers::from_array([
    ("Host", host),
    ("Content-Length", content_length.to_string()),
    ("Content-Type", content_type),
    ("Connection", "close"),
    ("Accept-Encoding", "identity"),
  ])
  if accept is Some(value) {
    fields.add("Accept", value)
  }
  if cookie is Some(value) {
    fields.add("Cookie", value)
  }
  if proxy_authorization is Some(value) {
    guard !value.is_empty() &&
      value.length() <= 1024 &&
      @http.valid_field_value(value) else {
      raise ClientError::BadUrl("invalid proxy authorization value")
    }
    fields.add("Proxy-Authorization", value)
  }
  let limits = @http.default_limits
  guard forward is None ||
    verb.text().length() + target.length() + " HTTP/1.1".length() + 1 <=
    limits.line else {
    raise ClientError::BadUrl("HTTP upload target exceeds the wire line limit")
  }
  @http.encode_request_head(head, verb, target, @http.Http11, fields)
  let bytes = head.to_bytes()
  guard forward is None ||
    (bytes.length() <= limits.head && bytes.length() <= 16384) else {
    raise ClientError::BadUrl("HTTP upload head exceeds the wire limit")
  }
  bytes
}

///|
fn h1_upload_response(
  url : Url,
  result : HttpForwardExchangeResult,
) -> Response {
  let headers = []
  result.head.headers.each((name, value) => {
    headers.push((@util.to_lower(name), value))
  })
  {
    status: result.head.status,
    body: result.body,
    headers,
    url: url.to_string(),
  }
}
