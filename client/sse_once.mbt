///|
/// Consume one direct, chunked or fixed-length HTTP/1.1 event stream.
/// Deliver events as bytes arrive; return an ID update only after complete HTTP body framing. The
/// byte budget or a callback returning false can end the call without a
/// cursor. Data-only events inherit the supplied cursor until the stream
/// changes or clears it; the supplied cursor is not itself an update.
/// A supplied cursor with edge SP or HTAB cannot round-trip through
/// HTTP and is rejected before connecting. Leave room in the budget to
/// observe EOF. The Client deadline
/// includes the callback. The connection always closes and is never pooled.
/// HTTPS, configured proxies, redirects, cookies, and reconnects are not
/// supported. Use only a trusted plain HTTP endpoint.
pub async fn Client::consume_sse_once(
  self : Client,
  url : String,
  max_bytes~ : Int32,
  last_event_id? : String,
  on_event~ : async (@sse.ReceivedEvent) -> Bool,
) -> (@sse.ClientEventEnd, String?) raise ClientError {
  self.check_sse_limits(max_bytes)
  let endpoint = sse_endpoint(url)
  let request = sse_request(endpoint, last_event_id)
  self.consume_sse_on(request, max_bytes, last_event_id, on_event, () => {
    dial_sse(endpoint, self.timeout_ms)
  })
}

///|
/// Consume one bounded event stream from direct HTTP or verified HTTPS.
/// Uses the configured deadline and body cap, and caller-owned resume cursor.
/// HTTPS negotiates HTTP/2 or HTTP/1.1 with system or explicit PEM trust.
/// No proxy, cookies, redirects, pooling, automatic reconnect, or downgrade.
/// The original plain-only consume_sse_once entry keeps its existing scope.
/// An explicit bearer token is sent only on this one direct verified HTTPS
/// exchange. The caller supplies it again for a resume; it is not stored.
pub async fn Client::consume_sse(
  self : Client,
  url : String,
  max_bytes~ : Int32,
  last_event_id? : String,
  bearer_token? : String,
  on_event~ : async (@sse.ReceivedEvent) -> Bool,
) -> (@sse.ClientEventEnd, String?) raise ClientError {
  match
    self.consume_sse_exchange(
      url,
      max_bytes,
      last_event_id,
      on_event,
      bearer_token?,
    ) {
    Served(result) => result
    UnopenedH2 => raise H2MuxIssue::MuxGoaway(0).client_error()
  }
}

///|
priv enum SseExchangeOutcome {
  Served((@sse.ClientEventEnd, String?))
  UnopenedH2
}

///|
async fn Client::consume_sse_exchange(
  self : Client,
  url : String,
  max_bytes : Int32,
  last_event_id : String?,
  on_event : async (@sse.ReceivedEvent) -> Bool,
  server_stopped? : Ref[Bool],
  on_retry_ms? : (Int32) -> Unit,
  bearer_token? : String,
  replace_unopened_h2~ : Bool = false,
  allow_plain_eof~ : Bool = false,
) -> SseExchangeOutcome raise ClientError {
  self.check_sse_limits(max_bytes)
  let endpoint = Url::parse(url)
  let authorization = sse_bearer_value(endpoint.scheme, bearer_token)
  if endpoint.scheme == "http" {
    let endpoint = sse_endpoint(url)
    let request = sse_request(endpoint, last_event_id)
    return Served(
      self.consume_sse_on(
        request,
        max_bytes,
        last_event_id,
        on_event,
        () => dial_sse(endpoint, self.timeout_ms),
        server_stopped?,
        on_retry_ms?,
        allow_plain_eof~,
      ),
    )
  }
  check_sse_authority(url, "expected an HTTPS SSE URL without a fragment")
  guard endpoint.scheme == "https" &&
    endpoint.port > 0 &&
    endpoint.port <= 65535 &&
    !endpoint.host.contains(":") &&
    endpoint.host
    .iter()
    .any(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) &&
    @http.normalize_host(endpoint.authority) is Some(_) else {
    raise BadUrl("expected a valid HTTPS SSE DNS origin")
  }
  let ca_file = match self.tls_trust {
    @tls.SystemRoot => None
    @tls.CustomPemFile(path) if !path.is_empty() => Some(path)
    _ => raise Io("SSE HTTPS requires verified TLS")
  }
  let target = sse_request_target(endpoint)
  check_sse_resume_cursor(last_event_id)
  let max_body = sse_max_body(self)
  @async.with_timeout(
    self.timeout_ms,
    async fn() {
      let lease = dial_verified_sse(
        endpoint,
        self.timeout_ms,
        ca_file.unwrap_or(""),
      )
      match lease.protocol {
        H1 => {
          defer lease.close()
          lease.write(
            sse_request_head(endpoint, target, last_event_id, authorization?),
          )
          Served(
            consume_sse_h1_body(
              limit => lease.read(limit),
              max_body,
              max_bytes,
              last_event_id,
              on_event,
              server_stopped?,
              on_retry_ms?,
              read_through_eof=limit => {
                lease.read(limit, require_close_notify=true)
              },
            ),
          )
        }
        H2 => {
          let session = H2MuxSession::open(lease)
          defer session.abort_session(MuxClosed)
          if replace_unopened_h2 && session.sse_retired_before_first_request() {
            return UnopenedH2
          }
          Served(
            session.consume_sse_h2(
              endpoint,
              max_body,
              max_bytes,
              last_event_id,
              authorization,
              on_event,
              server_stopped?,
              on_retry_ms?,
            ),
          )
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    err => raise_sse_exchange_error(err)
  }
}

///|
fn Client::check_sse_limits(
  self : Client,
  max_bytes : Int32,
) -> Unit raise ClientError {
  guard self.connect_proxy is None && self.forward_proxy is None else {
    raise Io("SSE does not support a configured proxy")
  }
  guard self.timeout_ms > 0 && max_bytes > 0 && self.max_body_bytes > 0L else {
    raise Io("invalid SSE exchange limits")
  }
}

///|
async fn Client::consume_sse_on(
  self : Client,
  request : Bytes,
  max_bytes : Int32,
  last_event_id : String?,
  on_event : async (@sse.ReceivedEvent) -> Bool,
  dial : async () -> &@server.Transport,
  server_stopped? : Ref[Bool],
  on_retry_ms? : (Int32) -> Unit,
  allow_plain_eof~ : Bool = false,
) -> (@sse.ClientEventEnd, String?) raise ClientError {
  @async.with_timeout(
    self.timeout_ms,
    async fn() {
      let channel = dial()
      defer channel.close()
      channel.write_all(request)
      let read = async fn(limit) { channel.read_some(max_len=limit) }
      consume_sse_h1_body(
        read,
        sse_max_body(self),
        max_bytes,
        last_event_id,
        on_event,
        server_stopped?,
        on_retry_ms?,
        read_through_eof?=if allow_plain_eof { Some(read) } else { None },
      )
    },
    error=ClientError::Timeout,
  ) catch {
    err => raise_sse_exchange_error(err)
  }
}

///|
fn sse_max_body(client : Client) -> Int32 {
  client.max_body_bytes.min(2147483647L).to_int()
}

///|
async fn[T] raise_sse_exchange_error(err : Error) -> T raise ClientError {
  if @async.is_being_cancelled() {
    @async.pause()
  }
  match err {
    ClientError::_ as err => raise err
    H2MuxError::MuxIssue(issue) => raise issue.client_error()
    HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise BodyTooLarge(limit)
    _ => raise Io("SSE exchange failed")
  }
}

///|
async fn dial_verified_sse(
  endpoint : Url,
  timeout_ms : Int32,
  ca_file : String,
) -> HttpsClientLease raise ClientError {
  try {
    let raw = @server.TcpTransport::connect_host(
      endpoint.host,
      port=endpoint.port.to_uint16(),
      timeout_ms~,
    )
    HttpsClientLease::open_direct(raw, endpoint.host, ca_file)
  } catch {
    @server.TcpConnectError::Timeout => raise Timeout
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise Connect("cannot connect to verified HTTPS SSE endpoint")
    }
  }
}

///|
async fn consume_sse_h1_body(
  read : async (Int32) -> Bytes?,
  max_body : Int32,
  max_bytes : Int32,
  last_event_id : String?,
  on_event : async (@sse.ReceivedEvent) -> Bool,
  server_stopped? : Ref[Bool],
  on_retry_ms? : (Int32) -> Unit,
  read_through_eof? : async (Int32) -> Bytes?,
) -> (@sse.ClientEventEnd, String?) {
  guard sse_response_prefix(
      read,
      allow_stop=server_stopped is Some(_),
      allow_close_delimited=read_through_eof is Some(_),
    )
    is Some((framing, rest)) else {
    if server_stopped is Some(flag) {
      flag.val = true
    }
    return (@sse.EndOfInput, None)
  }
  @sse.consume_client_events_with_cursor(
    read=sse_body_reader(read, framing, rest, max_body, read_through_eof?),
    on_event~,
    max_bytes~,
    initial_id=last_event_id.unwrap_or(""),
    on_retry_ms?,
  )
}

///|
fn sse_endpoint(raw : String) -> Url raise ClientError {
  check_sse_authority(raw, "expected a plain SSE URL without a fragment")
  plain_forward_url(raw, "expected a valid plain HTTP SSE URL")
}

///|
fn check_sse_authority(
  raw : String,
  message : String,
) -> Unit raise ClientError {
  guard raw.find("://") is Some(sep) && raw.find("#") is None else {
    raise BadUrl(message)
  }
  let rest = raw[sep + 3:]
  let end = rest
    .find("/")
    .unwrap_or(rest.length())
    .min(rest.find("?").unwrap_or(rest.length()))
  guard @http.normalize_host(rest[:end]) is Some(_) else {
    raise BadUrl("invalid SSE authority")
  }
}

///|
fn sse_bearer_value(
  scheme : String,
  token : String?,
) -> String? raise ClientError {
  guard token is Some(token) else { return None }
  guard scheme == "https" else {
    raise Io("SSE bearer authentication requires verified HTTPS")
  }
  guard valid_client_bearer_token(token[:]) else {
    raise Io("invalid SSE bearer token")
  }
  Some("Bearer " + token)
}

///|
/// Match the bounded bearer ASCII alphabet, with padding only at the end.
fn valid_client_bearer_token(token : StringView) -> Bool {
  if token.is_empty() || token.length() > 4096 {
    return false
  }
  let mut has_value = false
  let mut padding = false
  for c in token.iter() {
    if c == '=' {
      padding = true
    } else {
      guard !padding &&
        (
          (c >= 'A' && c <= 'Z') ||
          (c >= 'a' && c <= 'z') ||
          (c >= '0' && c <= '9') ||
          c == '-' ||
          c == '.' ||
          c == '_' ||
          c == '~' ||
          c == '+' ||
          c == '/'
        ) else {
        return false
      }
      has_value = true
    }
  }
  has_value
}

///|
fn sse_request(endpoint : Url, cursor : String?) -> Bytes raise ClientError {
  let target = sse_request_target(endpoint)
  check_sse_resume_cursor(cursor)
  sse_request_head(endpoint, target, cursor)
}

///|
fn sse_request_target(endpoint : Url) -> String raise ClientError {
  let target = if endpoint.query.is_empty() {
    endpoint.path
  } else {
    endpoint.path + "?" + endpoint.query
  }
  for unit in target.code_units() {
    guard unit >= 0x21 && unit <= 0x7E else {
      raise BadUrl("SSE target must use visible ASCII")
    }
  }
  target
}

///|
/// Bound the encoded header value, not the number of UTF-16 code units.
fn sse_cursor_fits_header_value(value : String) -> Bool {
  value.length() <= @http.default_limits.line &&
  @utf8.encode(value).length() <= @http.default_limits.line
}

///|
fn check_sse_resume_cursor(cursor : String?) -> Unit raise ClientError {
  if cursor is Some(value) && !value.is_empty() {
    guard @http.valid_field_value(value) else { raise Io("invalid SSE cursor") }
    // HTTP removes SP and HTAB at field edges; preserve opaque cursor identity.
    guard !value.has_prefix(" ") &&
      !value.has_prefix("\t") &&
      !value.has_suffix(" ") &&
      !value.has_suffix("\t") else {
      raise Io("SSE cursor has leading or trailing HTTP whitespace")
    }
  }
}

///|
fn sse_request_head(
  endpoint : Url,
  target : String,
  cursor : String?,
  authorization? : String,
) -> Bytes {
  let headers = @http.Headers::new()
  headers.add("Host", endpoint.authority)
  headers.add("Accept", "text/event-stream")
  headers.add("Accept-Encoding", "identity")
  headers.add("Connection", "close")
  if authorization is Some(value) {
    headers.add("Authorization", value)
  }
  if cursor is Some(value) && !value.is_empty() {
    headers.add("Last-Event-ID", value)
  }
  let head = @buffer.Buffer()
  @http.encode_request_head(head, @http.Get, target, @http.Http11, headers)
  head.to_bytes()
}

///|
async fn dial_sse(
  endpoint : Url,
  timeout_ms : Int32,
) -> &@server.Transport raise ClientError {
  let tcp = try {
    if endpoint.host.has_prefix("[") {
      @server.TcpTransport::connect_numeric(
        endpoint.authority,
        timeout_ms~,
        default_port=80,
      )
    } else {
      @server.TcpTransport::connect_host(
        endpoint.host,
        port=endpoint.port.to_uint16(),
        timeout_ms~,
      )
    }
  } catch {
    @server.TcpConnectError::Timeout => raise Timeout
    _ => raise Connect("cannot connect to SSE endpoint")
  }
  tcp
}

///|
async fn sse_response_prefix(
  read : async (Int32) -> Bytes?,
  allow_stop~ : Bool,
  allow_close_delimited~ : Bool = false,
) -> (@http.Framing, BytesView)? {
  let mut pending = b""[:]
  let mut interim = 0U
  for ;; {
    let (head, rest) = receive_forward_head(read, pending)
    if head.status >= 100 && head.status < 200 && head.status != 101 {
      guard interim < default_forward_informational_heads else {
        raise ClientError::Io("too many SSE informational responses")
      }
      interim += 1U
      pending = rest
      continue
    }
    if allow_stop && head.status == 204 && head.version is @http.Http11 {
      guard rest.is_empty() &&
        head.headers.get_all("content-length").is_empty() &&
        head.headers.get_all("transfer-encoding").is_empty() else {
        raise ClientError::Io("expected bodyless HTTP/1.1 204 for SSE")
      }
      return None
    }
    guard head.status == 200 && head.version is @http.Http11 else {
      raise ClientError::Io("expected HTTP/1.1 200 for SSE")
    }
    check_sse_media(head.headers)
    let framing = @http.framing_of(head.headers, is_request=false)
    if allow_close_delimited &&
      framing is @http.CloseDelimited &&
      head.headers.contains("transfer-encoding") {
      raise ClientError::Io("expected chunked or fixed-length SSE framing")
    }
    return Some((framing, rest))
  }
}

///|
fn check_sse_media(headers : @http.Headers) -> Unit raise ClientError {
  guard headers.get_all("content-type") is [media] else {
    raise ClientError::Io("expected one SSE Content-Type")
  }
  let essence = media[:media.find(";").unwrap_or(media.length())].trim()
  guard @util.eq_ignore_case(essence, "text/event-stream") else {
    raise ClientError::Io("expected text/event-stream")
  }
  guard headers.get_all("content-encoding") is [] ||
    (
      headers.get_all("content-encoding") is [coding] &&
      @util.eq_ignore_case(coding.trim(), "identity")
    ) else {
    raise ClientError::Io("unsupported SSE content encoding")
  }
}

///|
fn sse_body_reader(
  read : async (Int32) -> Bytes?,
  framing : @http.Framing,
  rest : BytesView,
  max_body : Int32,
  read_through_eof? : async (Int32) -> Bytes?,
) -> (async (Int32) -> Bytes?) raise ClientError {
  match framing {
    @http.Chunked => {
      let pull = ForwardChunkPull::new(read, rest, max_body)
      async fn(limit) { pull.next(limit).map(view => view.to_owned()) }
    }
    @http.None => fn(_limit) { None }
    @http.Length(length) => {
      guard length <= max_body.to_int64() else {
        raise BodyTooLarge(max_body.to_int64())
      }
      let mut pending = rest
      let mut remaining = length.to_int()
      async fn(limit) {
        if remaining == 0 {
          return None
        }
        let want = remaining.min(limit)
        let part = if pending.is_empty() {
          read_forward_chunk(read, want)
        } else {
          let take = pending.length().min(want)
          let bytes = pending[:take].to_owned()
          pending = pending[take:]
          bytes
        }
        remaining -= part.length()
        Some(part)
      }
    }
    @http.CloseDelimited if read_through_eof is Some(read_close) =>
      h1_eof_body_reader(read_close, rest, max_body)
    _ => raise Io("expected chunked or fixed-length SSE framing")
  }
}
