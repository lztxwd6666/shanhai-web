///|
/// Final response metadata for a scoped response stream. Body bytes are
/// delivered separately to the consumer, not collected in this value.
pub(all) struct ResponseStreamHead {
  status : Int32
  headers : Array[(String, String)]
  url : String
}

///|
/// Consume one bounded GET response over direct verified HTTPS or configured
/// HTTPS CONNECT. The final head is delivered before any nonempty body
/// chunks of at most 8 KiB; callbacks run sequentially inside the deadline.
/// Optional Accept and one bounded bearer for the verified origin; no cookies,
/// redirects, replay, retry, or pooling. HTTP/1.1 accepts fixed-length or chunked
/// bodies; HTTP/2 ends at END_STREAM.
pub async fn Client::receive_stream(
  self : Client,
  request : Request,
  on_head~ : async (ResponseStreamHead) -> Unit = _ => (),
  on_chunk~ : async (BytesView) -> Unit,
) -> ResponseStreamHead raise ClientError {
  let url = Url::parse(request.url)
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
  let ca = match self.tls_trust {
    @tls.CustomPemFile(file) => file
    _ => ""
  }
  try {
    match self.connect_proxy {
      Some(proxy) =>
        HttpsClientLease::open(
          connect_http_forward_peer(proxy.authority, self.timeout_ms),
          url.host,
          ca,
          tunnel=url,
          proxy_authorization?=self.proxy_auth,
        )
      None => {
        let raw = @server.TcpTransport::connect_host(
          url.host,
          port=url.port.to_uint16(),
          timeout_ms=self.timeout_ms,
        )
        HttpsClientLease::open_direct(raw, url.host, ca)
      }
    }
  } catch {
    ClientError::_ as err => raise err
    @server.TcpConnectError::Timeout => raise Timeout
    _ => raise Connect("cannot open verified HTTPS response stream")
  }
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
  lease.write(encoded.to_bytes())
  let read = limit => lease.read(limit)
  let mut pending = b""[:]
  let mut interim = 0U
  for ;; {
    let (head, rest) = receive_forward_head(read, pending)
    let plan = Some(
      plan_http_forward_response(Get, head, max_body_bytes=max_body.to_int64()),
    ) catch {
      HttpForwardResponseError::UnsupportedFraming(@http.Chunked) if head.status !=
        205 => None
      err => raise HttpForwardExchangeError::Decode(Delivery(err))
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
    let fields = []
    head.headers.each((name, value) => {
      fields.push((@util.to_lower(name), value))
    })
    let metadata = {
      status: head.status,
      headers: fields,
      url: url.to_string(),
    }
    on_head(metadata)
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
          on_chunk(part)
          left -= part.length()
        }
      }
      None => {
        let pull = ForwardChunkPull::new(read, rest, max_body)
        while pull.next(forward_exchange_chunk_limit) is Some(part) {
          on_chunk(part)
        }
      }
      Some(_) => ()
    }
    return metadata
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
