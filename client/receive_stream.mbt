///|
/// Final response metadata for a scoped response stream. Body bytes are
/// delivered separately to the consumer, not collected in this value.
pub(all) struct ResponseStreamHead {
  status : Int32
  headers : Array[(String, String)]
  url : String
}

///|
/// Consume one bounded GET over verified HTTPS (direct or configured CONNECT)
/// or trusted-network explicit HTTP (direct or configured forward proxy).
/// The final head precedes nonempty chunks of at most 8 KiB within one deadline.
/// HTTPS accepts optional Accept and a bounded origin bearer, without cookies.
/// Direct HTTP accepts optional Accept without credentials or cookies.
/// HTTP forwarding accepts no caller headers and uses only an opted-in scoped
/// cookie jar. Callback cancellation cleanup cannot resume delivery or turn an
/// expired deadline into success. No redirects, replay, retry or pooling.
/// H1 accepts fixed-length
/// or chunked bodies; verified H1 also accepts close-delimited bodies only
/// when TLS authenticates the peer's close. H2 ends at END_STREAM.
pub async fn Client::receive_stream(
  self : Client,
  request : Request,
  on_head~ : async (ResponseStreamHead) -> Unit = _ => (),
  on_chunk~ : async (BytesView) -> Unit,
) -> ResponseStreamHead raise ClientError {
  let url = Url::parse(request.url)
  if self.forward_proxy is Some(proxy) {
    return self.receive_forward_stream(request, url, proxy, on_head, on_chunk)
  }
  if url.scheme == "http" {
    return self.receive_direct_http_stream(request, url, on_head, on_chunk)
  }
  let target_length = url.path.length() +
    (if url.query.is_empty() { 0 } else { 1 + url.query.length() })
  guard target_length + "GET  HTTP/1.1".length() <= @http.default_limits.line &&
    url.authority.length() <= 1024 &&
    self.mux_transport_ok(
      url,
      allow_connect=true,
      require_idle=false,
      validate_jar=false,
    ) else {
    raise Io("unsupported verified HTTPS response stream request")
  }
  let (accept, authorization) = response_stream_metadata(request)
  let max_body = self.max_body_bytes.to_int()
  @async.with_timeout(
    self.timeout_ms,
    () => {
      let lease = self.open_response_stream_lease(url)
      let mut handed_off = false
      defer (if !handed_off { lease.close() })
      match lease.protocol {
        H1 =>
          receive_verified_h1_stream(
            lease, url, accept, authorization, max_body, on_head, on_chunk,
          )
        H2 => {
          handed_off = true
          let session = H2MuxSession::open(lease)
          defer session.abort_session(MuxClosed)
          session.receive_h2_stream(
            url, accept, authorization, max_body, on_head, on_chunk,
          )
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    H2MuxError::MuxIssue(issue) => raise issue.client_error()
    HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise BodyTooLarge(limit)
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise Io("verified HTTPS response stream failed")
    }
  }
}

///|
/// Reuse negotiated bearer validation but do not widen the streaming header set.
fn response_stream_metadata(
  request : Request,
) -> (String?, String?) raise ClientError {
  guard request.verb == "GET" && request.body.is_empty() else {
    raise Io("verified HTTPS response streams require a bodyless GET")
  }
  let (_, _, accept, fields) = default_https_request_shape(request)
  match fields {
    [] => (accept, None)
    [("authorization", value)] => (accept, Some(value))
    _ =>
      raise Io(
        "verified HTTPS response streams accept only Accept and one bearer header",
      )
  }
}

///|
async fn Client::open_response_stream_lease(
  self : Client,
  url : Url,
) -> HttpsClientLease raise ClientError {
  let (lease, _) = self.open_response_stream_tcp_lease(url)
  lease
}

///|
async fn Client::open_response_stream_tcp_lease(
  self : Client,
  url : Url,
) -> (HttpsClientLease, @server.TcpTransport) raise ClientError {
  let ca = match self.tls_trust {
    @tls.CustomPemFile(file) => file
    _ => ""
  }
  try {
    match self.connect_proxy {
      Some(proxy) => {
        let raw = connect_http_forward_tcp(
          proxy.authority,
          self.timeout_ms,
          fallback_other_family=true,
        )
        let lease = HttpsClientLease::open(
          raw,
          url.host,
          ca,
          tunnel=url,
          proxy_authorization?=self.proxy_auth,
        )
        (lease, raw)
      }
      None => {
        let raw = @server.TcpTransport::connect_host(
          url.host,
          port=url.port.to_uint16(),
          timeout_ms=self.timeout_ms,
        )
        (HttpsClientLease::open_direct(raw, url.host, ca), raw)
      }
    }
  } catch {
    ClientError::_ as err => raise err
    @server.TcpConnectError::Timeout => raise Timeout
    _ => raise Connect("cannot open verified HTTPS response stream")
  }
}

///|
fn encode_h1_stream_get(
  url : Url,
  accept : String?,
  authorization : String?,
) -> Bytes {
  let headers = @http.Headers::from_array([
    ("Host", url.authority),
    ("Accept-Encoding", "identity"),
    ("Connection", "close"),
  ])
  if accept is Some(value) {
    headers.add("Accept", value)
  }
  if authorization is Some(value) {
    headers.add("Authorization", value)
  }
  let target = if url.query.is_empty() {
    url.path
  } else {
    url.path + "?" + url.query
  }
  let encoded = @buffer.Buffer()
  @http.encode_request_head(encoded, @http.Get, target, @http.Http11, headers)
  encoded.to_bytes()
}

///|
async fn receive_verified_h1_stream(
  lease : HttpsClientLease,
  url : Url,
  accept : String?,
  authorization : String?,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  lease.write(encode_h1_stream_get(url, accept, authorization))
  receive_h1_stream(
    limit => lease.read(limit),
    url.to_string(),
    max_body,
    on_head,
    on_chunk,
    read_through_tls_close=limit => lease.read(limit, require_close_notify=true),
  )
}

///|
async fn receive_h1_stream(
  read : async (Int32) -> Bytes?,
  url : String,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
  proxy_response~ : Bool = false,
  retain_head? : (@http.ResponseHead) -> Unit,
  read_through_tls_close? : async (Int32) -> Bytes?,
) -> ResponseStreamHead {
  let mut pending = b""[:]
  let mut interim = 0U
  for ;; {
    let (head, rest) = receive_forward_head(read, pending)
    if proxy_response && head.status == 407 {
      raise ClientError::Connect("HTTP proxy requires authentication (407)")
    }
    let plan = h1_stream_response_plan(head, max_body) catch {
      Decode(Delivery(UnsupportedFraming(@http.CloseDelimited))) as err => {
        guard read_through_tls_close is Some(read_close) &&
          head.status != 205 &&
          !head.headers.contains("transfer-encoding") else {
          raise err
        }
        return consume_h1_tls_close_body(
          read_close, head, rest, url, max_body, on_head, on_chunk,
        )
      }
      err => raise err
    }
    if plan is Some(AwaitFinal) {
      guard interim < default_forward_informational_heads else {
        raise HttpForwardExchangeError::Decode(
          InformationalLimit(default_forward_informational_heads),
        )
      }
      interim += 1U
      pending = rest
      continue
    }
    return consume_h1_stream_final(
      read,
      head,
      rest,
      plan,
      url,
      max_body,
      on_head,
      on_chunk,
      retain_head?,
    )
  }
}

///|
fn h1_stream_response_plan(
  head : @http.ResponseHead,
  max_body : Int32,
) -> HttpForwardResponsePlan? raise HttpForwardExchangeError {
  Some(
    plan_http_forward_response(Get, head, max_body_bytes=max_body.to_int64()),
  ) catch {
    HttpForwardResponseError::UnsupportedFraming(@http.Chunked) if head.status !=
      205 => None
    err => raise Decode(Delivery(err))
  }
}

///|
/// A response callback may handle cancellation for cleanup. Before any
/// further delivery, credit or completion, propagate the pending signal.
/// No suspension occurs in the ordinary noncancelled case.
async fn propagate_response_stream_cancellation() -> Unit noraise {
  if @async.is_being_cancelled() {
    @async.pause()
  }
}

///|
async fn consume_h1_stream_final(
  read : async (Int32) -> Bytes?,
  head : @http.ResponseHead,
  rest : BytesView,
  plan : HttpForwardResponsePlan?,
  url : String,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
  retain_head? : (@http.ResponseHead) -> Unit,
) -> ResponseStreamHead {
  propagate_response_stream_cancellation()
  let metadata = h1_stream_head_metadata(head, url)
  if retain_head is Some(retain) {
    retain(head)
  }
  on_head(metadata)
  propagate_response_stream_cancellation()
  match plan {
    Some(FixedLength(n)) => {
      let mut left = n.to_int()
      let mut prefix = rest
      while left > 0 {
        let want = left.min(forward_exchange_chunk_limit)
        let part = if prefix.is_empty() {
          read_forward_chunk(read, want)[:]
        } else {
          let take = want.min(prefix.length())
          let part = prefix[:take]
          prefix = prefix[take:]
          part
        }
        propagate_response_stream_cancellation()
        on_chunk(part)
        propagate_response_stream_cancellation()
        left -= part.length()
      }
    }
    None => {
      let pull = ForwardChunkPull::new(read, rest, max_body)
      while pull.next(forward_exchange_chunk_limit) is Some(part) {
        propagate_response_stream_cancellation()
        on_chunk(part)
        propagate_response_stream_cancellation()
      }
    }
    Some(_) => ()
  }
  propagate_response_stream_cancellation()
  metadata
}

///|
fn h1_stream_head_metadata(
  head : @http.ResponseHead,
  url : String,
) -> ResponseStreamHead {
  let fields = []
  head.headers.each((name, value) => fields.push((@util.to_lower(name), value)))
  { status: head.status, headers: fields, url, }
}

///|
async fn consume_h1_tls_close_body(
  read : async (Int32) -> Bytes?,
  head : @http.ResponseHead,
  rest : BytesView,
  url : String,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  propagate_response_stream_cancellation()
  let pull = h1_eof_body_reader(read, rest, max_body)
  let metadata = h1_stream_head_metadata(head, url)
  on_head(metadata)
  propagate_response_stream_cancellation()
  while pull(forward_exchange_chunk_limit) is Some(bytes) {
    propagate_response_stream_cancellation()
    on_chunk(bytes[:])
    propagate_response_stream_cancellation()
  }
  propagate_response_stream_cancellation()
  metadata
}

///|
/// The caller supplies the allowed EOF boundary (authenticated close-notify
/// for TLS or ordinary EOF for a trusted plain subscription). The one-byte
/// read at the limit proves completion without delivering a byte over budget.
fn h1_eof_body_reader(
  read : async (Int32) -> Bytes?,
  rest : BytesView,
  max_body : Int32,
) -> (async (Int32) -> Bytes?) raise ClientError {
  guard rest.length() <= max_body else {
    raise ClientError::BodyTooLarge(max_body.to_int64())
  }
  let mut pending = rest
  let mut left = max_body
  async fn(limit) {
    let want = limit.min(forward_exchange_chunk_limit)
    let bytes = if !pending.is_empty() {
      let count = want.min(pending.length())
      let prefix = pending[:count].to_owned()
      pending = pending[count:]
      prefix
    } else {
      guard try_read_forward_chunk(read, want.min(left.max(1))) is Some(bytes) else {
        return None
      }
      bytes
    }
    guard bytes.length() <= left else {
      raise ClientError::BodyTooLarge(max_body.to_int64())
    }
    left -= bytes.length()
    Some(bytes)
  }
}

///|
test "verified response stream bearer admission keeps the narrow GET shape" {
  let request = Request::new(verb="GET", url="https://catalog.test/report")
  let token = "Bearer fixture.report_42~="
  let protected_report = request.header("aUtHoRiZaTiOn", token)
  assert_eq(response_stream_metadata(request), (None, None))
  assert_eq(
    response_stream_metadata(protected_report.header("Accept", "text/csv")),
    (Some("text/csv"), Some(token)),
  )
  for
    unsupported in [
      protected_report.header("Authorization", token),
      request.header("Authorization", "Basic Zml4dHVyZQ=="),
      protected_report.header("X-Request-Id", "report.42"),
      protected_report.header("Range", "bytes=0-31"),
      protected_report.header("Cookie", "theme=light"),
      protected_report.header("X-Other", "report"),
      protected_report.body(b"report"),
      { ..protected_report, verb: "POST", },
    ] {
    assert_true(
      (Ok(response_stream_metadata(unsupported)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}
