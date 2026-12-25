///|
/// The final response of one caller-owned HTTP forward exchange.
pub struct HttpForwardExchangeResult {
  head : @http.ResponseHead
  body : Bytes
  /// Extra bytes that arrived with the final head or body, not parsed again.
  unread : Bytes
}

///|
/// A failed single HTTP forward exchange; no errors result in a retry.
#derive(Debug)
pub(all) suberror HttpForwardExchangeError {
  /// The deadline must be positive.
  InvalidTimeout(Int32)
  /// The request could not be prepared; neither callback was invoked.
  Request(ClientError)
  /// The response could not be decoded or supported.
  Decode(HttpForwardResponseDecodeError)
  /// The write/read deadline expired.
  Timeout
  /// A caller-owned callback failed.
  CallbackFailed
  /// The callback reported EOF before the response was complete.
  UnexpectedEof
  /// A callback must return at least one byte and no more than requested.
  InvalidReadSize(limit~ : Int32, got~ : Int32)
  /// A close-delimited body exceeded the caller's byte cap.
  EofBodyLimit(Int32)
}

///|
let forward_exchange_chunk_limit : Int32 = 8192

///|
/// Send one GET or HEAD via callbacks for the same caller-owned proxy stream.
/// `write` receives the validated route and must write the whole head once.
/// `read(limit)` returns up to `limit` bytes or `None` for EOF, never empty data.
/// The cooperative deadline covers both callbacks. The caller owns peer
/// selection, connection lifetime and any unread bytes; there is no dial,
/// fallback, retry, redirect, or close in this operation.
pub async fn HttpForwardProxy::exchange_once(
  self : HttpForwardProxy,
  read_verb : HttpForwardReadMethod,
  destination : StringView,
  write~ : async (HttpForwardRoute, BytesView) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  max_informational_heads~ : UInt32 = default_forward_informational_heads,
) -> HttpForwardExchangeResult raise HttpForwardExchangeError {
  self.exchange_forward(
    read_verb,
    destination,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    max_informational_heads~,
    allow_eof_body=false,
  )
}

///|
/// Opt in to an unencoded, close-delimited response body for a legacy proxy.
/// Fixed-length and bodyless responses keep the exchange_once behavior.
/// EOF terminates close-delimited bodies, so this mode cannot distinguish
/// a complete legacy body from a connection that ended early.
pub async fn HttpForwardProxy::exchange_once_with_eof_body(
  self : HttpForwardProxy,
  read_verb : HttpForwardReadMethod,
  destination : StringView,
  write~ : async (HttpForwardRoute, BytesView) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  max_informational_heads~ : UInt32 = default_forward_informational_heads,
) -> HttpForwardExchangeResult raise HttpForwardExchangeError {
  self.exchange_forward(
    read_verb,
    destination,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    max_informational_heads~,
    allow_eof_body=true,
  )
}

///|
async fn HttpForwardProxy::exchange_forward(
  self : HttpForwardProxy,
  read_verb : HttpForwardReadMethod,
  destination : StringView,
  write~ : async (HttpForwardRoute, BytesView) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  max_informational_heads~ : UInt32,
  allow_eof_body~ : Bool,
  allow_chunked_body~ : Bool = false,
  proxy_authorization? : String,
  origin_cookie? : String,
  origin_accept? : String,
  buffered_post? : BufferedForwardPost,
) -> HttpForwardExchangeResult raise HttpForwardExchangeError {
  guard timeout_ms > 0 else { raise InvalidTimeout(timeout_ms) }
  guard max_body_bytes >= 0 else {
    raise Decode(Delivery(InvalidBodyLimit(max_body_bytes.to_int64())))
  }
  let (route, head) = try {
    match buffered_post {
      Some(post) => {
        let route = self.plan(destination)
        let head = h1_upload_head(
          post.url,
          @http.Post,
          post.content_type,
          Some(post.length),
          origin_accept,
          origin_cookie,
          forward=(route, proxy_authorization),
        )
        (route, head)
      }
      None => {
        let request = @buffer.Buffer()
        let route = self.write_head_with_auth(
          request,
          read_verb,
          destination,
          proxy_authorization,
          origin_cookie?,
          origin_accept?,
        )
        (route, request.to_bytes())
      }
    }
  } catch {
    err => raise Request(err)
  }
  @async.with_timeout(
    timeout_ms,
    async fn() {
      write(route, head[:]) catch {
        _ => raise CallbackFailed
      }
      receive_forward_response(
        read_verb, read, max_body_bytes, max_informational_heads, allow_eof_body,
        allow_chunked_body,
      )
    },
    error=HttpForwardExchangeError::Timeout,
  ) catch {
    HttpForwardExchangeError::_ as err => raise err
    _ => raise CallbackFailed
  }
}

///|
async fn receive_forward_response(
  read_verb : HttpForwardReadMethod,
  read : async (Int32) -> Bytes?,
  max_body_bytes : Int32,
  max_informational_heads : UInt32,
  allow_eof_body : Bool,
  allow_chunked_body : Bool,
  preserve_chunk_headers~ : Bool = false,
) -> HttpForwardExchangeResult raise HttpForwardExchangeError {
  let mut pending = b""[:]
  let mut informational = 0U
  for ;; {
    let (head, rest) = receive_forward_head(read, pending)
    let plan = plan_http_forward_response(
      read_verb,
      head,
      max_body_bytes=max_body_bytes.to_int64(),
    ) catch {
      HttpForwardResponseError::UnsupportedFraming(@http.Chunked) as err => {
        guard allow_chunked_body else { raise Decode(Delivery(err)) }
        let (body, unread) = receive_forward_chunked_body(
          read,
          rest,
          max_body_bytes,
          reset_content=head.status == 205,
        )
        if !preserve_chunk_headers {
          ignore(head.headers.remove("transfer-encoding"))
          ignore(head.headers.remove("trailer"))
        }
        return { head, body, unread, }
      }
      HttpForwardResponseError::UnsupportedFraming(@http.CloseDelimited) as err => {
        if allow_eof_body &&
          head.status != 205 &&
          !head.headers.contains("transfer-encoding") {
          let body = receive_forward_eof_body(read, rest, max_body_bytes)
          return { head, body, unread: b"", }
        }
        raise Decode(Delivery(err))
      }
      err => raise Decode(Delivery(err))
    }
    match plan {
      AwaitFinal => {
        guard informational < max_informational_heads else {
          raise Decode(InformationalLimit(max_informational_heads))
        }
        informational += 1U
        pending = rest
      }
      NoBody => return { head, body: b"", unread: rest.to_owned(), }
      FixedLength(n) => {
        let (body, unread) = receive_forward_body(read, rest, n.to_int())
        return { head, body, unread, }
      }
    }
  }
}

///|
async fn receive_forward_head(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
) -> (@http.ResponseHead, BytesView) raise HttpForwardExchangeError {
  let buffer = @buffer.from_bytes(pending)
  for ;; {
    let prefix = buffer.to_bytes()
    let decoded = @http.parse_response_head(prefix) catch {
      err => raise Decode(DecodeHead(err))
    }
    match decoded {
      Complete(head, consumed) => return (head, prefix[consumed:])
      Incomplete => {
        let remaining = @http.default_limits.head - buffer.length()
        let chunk = read_forward_chunk(read, remaining)
        buffer.write_bytesview(chunk)
      }
    }
  }
}

///|
async fn receive_forward_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  length : Int32,
) -> (Bytes, Bytes) raise HttpForwardExchangeError {
  if pending.length() >= length {
    return (pending[:length].to_owned(), pending[length:].to_owned())
  }
  let body = @buffer.Buffer()
  let unread = append_forward_body(read, pending, length, body)
  (body.to_bytes(), unread.to_owned())
}

///|
async fn append_forward_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  length : Int32,
  body : @buffer.Buffer,
) -> BytesView raise HttpForwardExchangeError {
  let ready = pending.length().min(length)
  body.write_bytesview(pending[:ready])
  let mut remaining = length - ready
  while remaining > 0 {
    let chunk = read_forward_chunk(read, remaining)
    body.write_bytesview(chunk)
    remaining -= chunk.length()
  }
  pending[ready:]
}

///|
async fn receive_forward_eof_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  max_body_bytes : Int32,
) -> Bytes raise HttpForwardExchangeError {
  guard pending.length() <= max_body_bytes else {
    raise EofBodyLimit(max_body_bytes)
  }
  let body = @buffer.from_bytes(pending)
  for ;; {
    let remaining = max_body_bytes - body.length()
    // An exact-limit body still needs EOF; permit a one-byte probe.
    let limit = if remaining > 0 { remaining } else { 1 }
    guard try_read_forward_chunk(read, limit) is Some(chunk) else {
      return body.to_bytes()
    }
    guard chunk.length() <= remaining else {
      raise EofBodyLimit(max_body_bytes)
    }
    body.write_bytesview(chunk)
  }
}

///|
async fn read_forward_chunk(
  read : async (Int32) -> Bytes?,
  remaining : Int32,
) -> Bytes raise HttpForwardExchangeError {
  guard try_read_forward_chunk(read, remaining) is Some(chunk) else {
    raise UnexpectedEof
  }
  chunk
}

///|
async fn try_read_forward_chunk(
  read : async (Int32) -> Bytes?,
  remaining : Int32,
) -> Bytes? raise HttpForwardExchangeError {
  // Even an immediately completing callback must allow the deadline to run.
  @async.pause()
  let limit = remaining.min(forward_exchange_chunk_limit)
  let received = read(limit) catch { _ => raise CallbackFailed }
  if @async.is_being_cancelled() {
    @async.pause()
  }
  guard received is Some(chunk) else { return None }
  guard chunk.length() > 0 && chunk.length() <= limit else {
    raise InvalidReadSize(limit~, got=chunk.length())
  }
  Some(chunk)
}
