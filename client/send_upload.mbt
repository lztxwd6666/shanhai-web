///|
/// Stream a POST, PUT, or PATCH of known nonnegative Content-Length.
/// Explicit http:// uses cleartext HTTP/1.1, directly or via a configured
/// HTTP forward proxy; use it only on a trusted network.
/// HTTPS always verifies the origin.
/// For HTTPS, ALPN selects HTTP/1.1 or HTTP/2 before the first producer call. The Request must have an empty buffered body and may carry
/// one bounded Accept field. Verified HTTPS also accepts one explicit bounded
/// origin Bearer, never sent to the CONNECT proxy. A zero length never invokes
/// the producer. Supply nonempty chunks of at most 16 KiB; no EOF
/// pull is made after the declared length. The cooperative Client deadline covers the
/// whole exchange. HTTP/1.1 accepts fixed-length, chunked, bodyless, and
/// close-delimited replies.
/// Completed responses update the ordinary host cookie jar.
///
/// An explicitly configured HTTPS CONNECT proxy is used without direct
/// fallback; proxy credentials are sent only in CONNECT. Eligible direct
/// HTTP/2 uploads can temporarily own an idle pooled session; other requests
/// cannot borrow it during upload. Direct HTTPS/H1 may reuse an idle direct
/// lease only when the full request is acknowledged and the response leaves
/// a persistent, clean connection. On Linux, an otherwise eligible fresh
/// direct HTTPS connection can join the pool under the same ownership checks
/// after the upload. Plain HTTP and CONNECT remain unpooled.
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
  self.send_stream(request, content_type~, content_length~, next_chunk~)
}

///|
/// Stream a POST, PUT, or PATCH. A supplied Content-Length uses the same
/// rules as send_upload. Without a length, verified HTTPS (direct or with
/// CONNECT) and trusted-network HTTP (direct or with a forward proxy) are
/// supported. HTTP/1.1 uses chunked framing; HTTP/2 ends on producer EOF
/// without a Content-Length.
/// Direct HTTPS HTTP/1.1 may exclusively borrow a clean idle connection
/// and return it after a complete exchange.
/// Direct HTTPS/2 may also exclusively borrow a clean idle session, and
/// return it after a complete exchange if the session is quiescent.
/// Chunks must be nonempty and at most 16 KiB. No redirect, retry, or replay.
pub async fn Client::send_stream(
  self : Client,
  request : Request,
  content_type~ : String,
  content_length? : Int64,
  next_chunk~ : async () -> Bytes?,
) -> Response raise ClientError {
  let url = Url::parse(request.url)
  guard content_length is Some(_) ||
    (url.scheme == "https" && self.forward_proxy is None) ||
    (url.scheme == "http" && self.connect_proxy is None) else {
    raise ClientError::Io("unsupported unknown-length upload transport")
  }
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
    mux_cookie_eligible(self.request_cookie_header(url))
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
    content_length.unwrap_or(0L) >= 0L &&
    h2_upload_valid_content_type(content_type) else {
    raise ClientError::Io("invalid negotiated upload request")
  }
  // Only the previously admitted verified HTTPS origin may receive the
  // explicit Bearer. Cleartext (direct or forward proxy) remains Accept-only.
  let (accept, authorization) = if url.scheme == "https" {
    exchange_stream_headers(request)
  } else {
    (h2_upload_accept(request), None)
  }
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
        if remaining == Some(0L) {
          return None
        }
        match next_chunk() {
          Some(bytes) => {
            guard !bytes.is_empty() && bytes.length() <= 16384 else {
              raise ClientError::Io("upload producer returned an invalid chunk")
            }
            if remaining is Some(left) {
              guard bytes.length().to_int64() <= left else {
                raise ClientError::Io(
                  "upload producer exceeded the declared length",
                )
              }
              remaining = Some(left - bytes.length().to_int64())
            }
            Some(bytes)
          }
          None => {
            guard remaining is None else {
              raise ClientError::Io(
                "upload producer ended before the declared length",
              )
            }
            None
          }
        }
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
            connect_http_forward_tcp(
              proxy_route.proxy_authority,
              timeout_ms,
              fallback_other_family=true,
            )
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
      if url.scheme == "https" &&
        self.connect_proxy is None &&
        self.max_idle_per_host > 0 &&
        physical_equal(epoch, self.h2_epoch.val) {
        let key = (negotiated_origin_of(url), ca_file)
        if self.checkout_h1_upload(key) is Some((lease, raw)) {
          let mut returned = false
          defer (if !returned { lease.close() })
          let cookie = self.upload_cookie(url)
          let head = h1_upload_head(
            url,
            verb,
            content_type,
            content_length,
            accept,
            cookie,
            persistent=true,
            authorization?,
          )
          let completion = with_h1_raw_lanes(raw, lease.read_wire, pull, (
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
          if @async.is_being_cancelled() {
            @async.pause()
          }
          returned = self.return_h1_upload(
            url, ca_file, epoch, lease, verb, completion,
          )
          return h1_upload_response(url, completion.response)
        }
      }
      if self.mux_transport_ok(url, allow_jar=true) {
        let key = self.mux_pool_key(url)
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
            let unknown = content_length is None
            let fully_written = if unknown { Some(Ref(false)) } else { None }
            let response = entry.session.exchange_upload(
              url,
              content_type,
              content_length,
              pull,
              accept,
              max_body_bytes,
              cookie?,
              verb~,
              fully_written?,
              unknown_lookahead=unknown,
              authorization?,
            )
            if fully_written is Some(written) {
              if @async.is_being_cancelled() {
                @async.pause()
              }
              if written.val && entry.session.cold_upload_quiescent() {
                returned = self.return_h2_upload(key, epoch, entry)
              }
            } else {
              returned = self.return_h2_upload(key, epoch, entry)
            }
            return response
          }
        }
      }
      let (raw, tunnel, proxy_authorization) = match self.connect_proxy {
        Some(proxy) =>
          (
            connect_http_forward_tcp(
              proxy.authority,
              timeout_ms,
              fallback_other_family=true,
            ),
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
      let lease = if tunnel is Some(destination) {
        HttpsClientLease::open(
          raw,
          url.host,
          ca_file,
          tunnel=destination,
          proxy_authorization?,
        )
      } else {
        HttpsClientLease::open_direct(raw, url.host, ca_file)
      }
      let mut handed_off = false
      defer (if !handed_off { lease.close() })
      let cookie = self.upload_cookie(url)
      let may_return = tunnel is None &&
        self.mux_transport_ok(url, allow_jar=true) &&
        physical_equal(epoch, self.h2_epoch.val)
      match lease.protocol {
        H2 => {
          let session = H2MuxSession::open(lease)
          handed_off = true
          let mut returned = false
          defer (if !returned { session.abort_session(MuxClosed) })
          let fully_written = Ref(false)
          let receipt = session.exchange_upload(
            url,
            content_type,
            content_length,
            pull,
            accept,
            max_body_bytes,
            cookie?,
            verb~,
            fully_written~,
            unknown_lookahead=content_length is None,
            authorization?,
          )
          if @async.is_being_cancelled() {
            @async.pause()
          }
          if may_return && fully_written.val && session.cold_upload_quiescent() {
            let key = self.mux_pool_key(url)
            returned = self.return_h2_upload(key, epoch, {
              opened_at: lease.opened_at,
              session,
            })
          }
          receipt
        }
        H1 => {
          let persistent = may_return && lease.direct_h1_socket_state() == 1
          let head = h1_upload_head(
            url,
            verb,
            content_type,
            content_length,
            accept,
            cookie,
            persistent~,
            authorization?,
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
          if @async.is_being_cancelled() {
            @async.pause()
          }
          if persistent {
            handed_off = self.return_h1_upload(
              url, ca_file, epoch, lease, verb, result,
            )
          }
          h1_upload_response(url, result.response)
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
      self.receive_cookie(url, value)
    }
  }
  response
}

///|
fn Client::upload_cookie(self : Client, url : Url) -> String? raise ClientError {
  let cookie = self.request_cookie_header(url)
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
  content_length : Int64?,
  accept : String?,
  cookie : String?,
  forward? : (HttpForwardRoute, String?),
  persistent~ : Bool = false,
  authorization? : String,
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
    ("Content-Type", content_type),
    ("Accept-Encoding", "identity"),
  ])
  match content_length {
    Some(length) => fields.add("Content-Length", length.to_string())
    None => fields.add("Transfer-Encoding", "chunked")
  }
  if !persistent {
    fields.add("Connection", "close")
  }
  if accept is Some(value) {
    fields.add("Accept", value)
  }
  if cookie is Some(value) {
    fields.add("Cookie", value)
  }
  if authorization is Some(value) {
    guard forward is None &&
      url.scheme == "https" &&
      valid_client_bearer_authorization(value) else {
      raise ClientError::Io(
        "streaming POST authorization requires verified HTTPS",
      )
    }
    fields.add("Authorization", value)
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

///|
/// Move only an already-idle concrete direct lease to the upload owner.
/// No await separates the eligibility check and removal.
fn Client::checkout_h1_upload(
  self : Client,
  key : (String, String),
) -> (HttpsClientLease, @server.TcpTransport)? {
  guard self.negotiated_idle.get(key) is Some(leases) && !leases.is_empty() else {
    return None
  }
  let lease = leases[leases.length() - 1]
  guard lease.direct_tcp is Some(raw) &&
    lease.direct_h1_read_quiescent() &&
    verified_h2_pending(lease.handle) == 0 else {
    return None
  }
  match lease.direct_h1_socket_state() {
    1 => ()
    0 => {
      ignore(leases.pop())
      lease.close()
      return None
    }
    _ => return None
  }
  ignore(leases.pop())
  Some((lease, raw))
}

///|
/// Only called after the task group has joined the raw workers. Do not wait
/// for a pool slot and never replace a lease acquired in the meantime.
fn Client::return_h1_upload(
  self : Client,
  url : Url,
  ca_file : String,
  epoch : Ref[Bool],
  lease : HttpsClientLease,
  verb : @http.Method,
  completion : H1UploadCompletion,
) -> Bool {
  guard physical_equal(epoch, self.h2_epoch.val) &&
    completion.request_fully_acked &&
    completion.raw_lanes_idle &&
    https_client_h1_persistent(verb, completion.response) &&
    lease.direct_h1_read_quiescent() &&
    lease.direct_h1_socket_state() == 1 &&
    verified_h2_pending(lease.handle) == 0 &&
    self.idle_count_for_origin(url) < self.max_idle_per_host else {
    return false
  }
  let key = (negotiated_origin_of(url), ca_file)
  let leases = self.negotiated_idle.get_or_init(key, () => [])
  guard leases.is_empty() else { return false }
  leases.push(lease)
  true
}
