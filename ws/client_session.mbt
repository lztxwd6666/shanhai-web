///|
/// Close information observed from the peer after validating the wire payload.
/// An empty wire payload has no code and an empty reason.
pub(all) struct ClientPeerClose {
  code : Int32?
  reason : String
}

///|
/// An owned native WebSocket session. Compression is explicit.
/// Each operation has a deadline; an application owns one operation at a
/// time. Abort releases the transport without a close handshake.
struct ClientSession {
  transport : &@server.Transport
  timeout_ms : Int32
  finish_tls : (async () -> Unit)?
  compressed : Bool
  mut pending : Bytes
  mut closed : Bool
  mut observed_close : ClientPeerClose?
  mut active : @async.Timer?
  inbox : Array[Message]
  mut inbox_bytes : Int32
  mut fragment : @buffer.Buffer
  mut fragment_kind : Opcode?
  mut fragment_compressed : Bool
  mut fragment_frames : Int32
}

///|
/// Failure of an owned WebSocket session operation.
#derive(Debug)
pub(all) suberror ClientSessionError {
  InvalidEndpoint
  InvalidDeadline
  Opening(ClientOpeningExchangeError)
  Connect(@server.TcpConnectError)
  Tls(@server.VerifiedClientTlsError)
  Timeout
  Disconnected
  Busy
  EntropyUnavailable
  Frame(FrameError)
  UnexpectedEof
  UnexpectedFrame
  MessageLimit
  InvalidText
  InvalidClose
  CompressionUnavailable
  CompressionFailed
  IoFailed
}

///|
/// Connect directly to a DNS or IPv4 host, or bracketed numeric IPv6 host,
/// using plaintext WebSocket (ws://). Supply the port separately in all
/// cases. The target is an encoded origin-form path and query.
/// No TLS, proxy, redirects, subprotocols, extension negotiation or reconnect.
/// A single deadline covers TCP setup and the opening handshake. DNS
/// connection failure may try one opposite-family address before sending
/// the opening; numeric peers are tried once and the opening is never replayed.
pub async fn ClientSession::connect(
  host : StringView,
  port~ : UInt16 = 80,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
) -> ClientSession raise ClientSessionError {
  open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => dial_ws_plain(host, port, timeout_ms),
    compressed=false,
    allow_ipv6=true,
  ).0
}

///|
/// Open a direct verified WebSocket session over TLS (wss://) to a DNS
/// hostname, using system roots or an explicit PEM trust file. No ALPN
/// offer, unverified option, proxy, redirect or plaintext fallback.
/// An explicit bearer token is validated before dialing, then sent only
/// in this verified TLS opening. Invalid token input raises InvalidEndpoint.
pub async fn ClientSession::connect_tls(
  host : StringView,
  port~ : UInt16 = 443,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
  ca_file? : String,
  bearer_token? : String,
) -> ClientSession raise ClientSessionError {
  let authorization = client_opening_bearer(true, bearer_token)
  open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => dial_ws_tls(host, port, timeout_ms, ca_file),
    compressed=false,
    authorization?,
  ).0
}

///|
/// Open an owned WebSocket session requiring both no-context-takeover
/// permessage-deflate flags. Specify secure=true for verified WSS or
/// secure=false for a trusted plaintext WS endpoint (DNS, IPv4 or bracketed
/// numeric IPv6 with separate port). Plaintext DNS may try one other-family
/// TCP peer before sending the opening. No silent fallback if the provider or
/// negotiated parameters are unavailable.
pub async fn ClientSession::connect_deflate(
  host : StringView,
  port~ : UInt16,
  secure~ : Bool,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
  ca_file? : String,
) -> ClientSession raise ClientSessionError {
  guard @deflate.available() else { raise CompressionUnavailable }
  guard secure || ca_file is None else { raise InvalidEndpoint }
  open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => {
      if secure {
        dial_ws_tls(host, port, timeout_ms, ca_file)
      } else {
        dial_ws_plain(host, port, timeout_ms)
      }
    },
    compressed=true,
    allow_ipv6=!secure,
  ).0
}

///|
/// Open a direct session requiring the peer to select this exact application
/// subprotocol. Use secure=true for verified TLS or secure=false for a
/// trusted plaintext peer. Set compressed=true to require stateless
/// permessage-deflate with both no-context-takeover flags as well.
/// Plaintext mode also accepts bracketed numeric IPv6 with separate port.
/// Plaintext DNS may try one other-family TCP peer before the opening.
/// A bearer credential requires verified TLS and is only sent on this opening.
pub async fn ClientSession::connect_protocol(
  host : StringView,
  protocol~ : String,
  port~ : UInt16,
  secure~ : Bool,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
  ca_file? : String,
  bearer_token? : String,
  compressed~ : Bool = false,
) -> ClientSession raise ClientSessionError {
  guard @http.is_token(protocol) &&
    protocol.length() <= 256 &&
    (secure || ca_file is None) else {
    raise InvalidEndpoint
  }
  let authorization = client_opening_bearer(secure, bearer_token)
  guard !compressed || @deflate.available() else {
    raise CompressionUnavailable
  }
  open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => {
      if secure {
        dial_ws_tls(host, port, timeout_ms, ca_file)
      } else {
        dial_ws_plain(host, port, timeout_ms)
      }
    },
    compressed~,
    allow_ipv6=!secure,
    protocols=[protocol],
    authorization?,
  ).0
}

///|
/// Open one direct verified TLS session offering 1–8 distinct application
/// subprotocols. The peer must select an offered token; return it with the
/// owned session. An explicit bearer is sent only on this verified opening.
/// No compression, redirect, downgrade or redial.
pub async fn ClientSession::connect_tls_protocols(
  host : StringView,
  protocols~ : Array[String],
  port~ : UInt16,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
  ca_file? : String,
  bearer_token? : String,
) -> (ClientSession, String) raise ClientSessionError {
  guard protocols.length() >= 1 && protocols.length() <= 8 else {
    raise InvalidEndpoint
  }
  let offers = []
  for token in protocols {
    guard token.length() <= 256 &&
      @http.is_token(token) &&
      !offers.contains(token) else {
      raise InvalidEndpoint
    }
    offers.push(token)
  }
  let authorization = client_opening_bearer(true, bearer_token)
  let (session, selection) = open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => dial_ws_tls(host, port, timeout_ms, ca_file),
    compressed=false,
    protocols=offers,
    authorization?,
  )
  guard selection is Some(selected) else {
    session.abort()
    raise Opening(Handshake(UnofferedSubprotocol))
  }
  (session, selected)
}

///|
fn client_opening_bearer(
  secure : Bool,
  token : String?,
) -> String? raise ClientSessionError {
  guard token is Some(token) else { return None }
  guard secure && ws_bearer_value(token) is Some(value) else {
    raise InvalidEndpoint
  }
  Some(value)
}

///|
test "protocol opening bearer precondition requires verified mode" {
  assert_eq(client_opening_bearer(false, None), None)
  assert_eq(
    client_opening_bearer(true, Some("fixture")),
    Some("Bearer fixture"),
  )
  let refused = try {
    ignore(client_opening_bearer(false, Some("fixture")))
    false
  } catch {
    InvalidEndpoint => true
    _ => false
  }
  assert_true(refused)
}

///|
fn ws_bearer_value(token : String) -> String? {
  guard !token.is_empty() && token.length() <= 4096 else { return None }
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
        return None
      }
      has_value = true
    }
  }
  guard has_value else { return None }
  Some("Bearer " + token)
}

///|
test "WSS bearer input is bounded and uses the explicit ASCII alphabet" {
  assert_eq(ws_bearer_value("fixture.v1_~+/="), Some("Bearer fixture.v1_~+/="))
  assert_eq(ws_bearer_value(""), None)
  assert_eq(ws_bearer_value("a b"), None)
  assert_eq(ws_bearer_value("a=b"), None)
  assert_eq(ws_bearer_value("="), None)
  assert_eq(ws_bearer_value("é"), None)
  assert_eq(ws_bearer_value("a".repeat(4097)), None)
}

///|
async fn dial_ws_tls(
  host : StringView,
  port : UInt16,
  timeout_ms : Int32,
  ca_file : String?,
) -> (&@server.Transport, (async () -> Unit)?) raise ClientSessionError {
  let transport = @server.VerifiedClientTlsTransport::connect(
    host,
    port~,
    timeout_ms~,
    ca_file?,
  ) catch {
    @server.VerifiedClientTlsError::Timeout => raise ClientSessionError::Timeout
    err => raise ClientSessionError::Tls(err)
  }
  (transport, Some(() => transport.shutdown()))
}

///|
async fn open_client_session(
  host : StringView,
  port : UInt16,
  target : StringView,
  timeout_ms : Int32,
  dial : async () -> (&@server.Transport, (async () -> Unit)?),
  compressed~ : Bool,
  allow_ipv6~ : Bool = false,
  protocols~ : Array[String] = [],
  authorization? : String,
) -> (ClientSession, String?) raise ClientSessionError {
  guard timeout_ms > 0 else { raise InvalidDeadline }
  let authority = client_session_authority(host, port, allow_ipv6)
  guard valid_client_opening_target(target) else { raise InvalidEndpoint }
  let mut owned : &@server.Transport? = None
  defer (if owned is Some(transport) { transport.close() })
  let session = @async.with_timeout(
    timeout_ms,
    async fn() {
      let (transport, finish_tls) = dial()
      owned = Some(transport)
      let (opening, selected) = exchange_opening_mode(
        authority,
        target,
        bytes => transport.write_all(bytes[:]),
        limit => transport.read_some(max_len=limit),
        timeout_ms,
        allow_interim=true,
        compressed~,
        protocols~,
        authorization?,
      ) catch {
        ClientOpeningExchangeError::Timeout => raise ClientSessionError::Timeout
        err => raise ClientSessionError::Opening(err)
      }
      (
        ClientSession::from_opening(
          transport,
          timeout_ms,
          finish_tls,
          compressed,
          opening.unread,
        ),
        selected,
      )
    },
    error=ClientSessionError::Timeout,
  ) catch {
    ClientSessionError::_ as err => raise err
    _ => raise IoFailed
  }
  if @async.is_being_cancelled() {
    @async.pause()
  }
  owned = None
  session
}

///|
fn ClientSession::from_opening(
  transport : &@server.Transport,
  timeout_ms : Int32,
  finish_tls : (async () -> Unit)?,
  compressed : Bool,
  pending : Bytes,
) -> ClientSession {
  {
    transport,
    timeout_ms,
    finish_tls,
    compressed,
    pending,
    closed: false,
    observed_close: None,
    active: None,
    inbox: [],
    inbox_bytes: 0,
    fragment: @buffer.Buffer(),
    fragment_kind: None,
    fragment_compressed: false,
    fragment_frames: 0,
  }
}

///|
/// The last valid Close received from the peer, if any. A local abort alone
/// records nothing. This is receipt metadata, not proof of TLS shutdown.
pub fn ClientSession::peer_close(self : ClientSession) -> ClientPeerClose? {
  self.observed_close
}

///|
/// Release the owned connection immediately, without TLS shutdown. Safe to call
/// after normal close. An operation still waiting on this session is woken
/// with Disconnected rather than waiting out its deadline.
pub fn ClientSession::abort(self : ClientSession) -> Unit {
  if self.active is Some(deadline) {
    self.active = None
    deadline.cancel(err=ClientSessionError::Disconnected)
  }
  self.inbox.clear()
  self.inbox_bytes = 0
  self.release_transport()
}

///|
fn ClientSession::release_transport(self : ClientSession) -> Unit {
  if !self.closed {
    self.closed = true
    self.pending = b""
    self.fragment = @buffer.Buffer()
    self.fragment_kind = None
    self.fragment_frames = 0
    self.transport.close()
  }
}

///|
async fn[T] ClientSession::operation(
  self : ClientSession,
  action : async () -> T,
) -> T raise ClientSessionError {
  guard !self.closed else { raise Disconnected }
  guard self.active is None else { raise Busy }
  let deadline = @async.Timer(self.timeout_ms)
  self.active = Some(deadline)
  let mut complete = false
  defer {
    self.active = None
    deadline.cancel()
    if !complete {
      self.abort()
    }
  }
  let mut result : T? = None
  @async.with_task_group(group => {
    // Closing a descriptor alone need not wake an already suspended read.
    // This same watcher handles both the deadline and an explicit local abort.
    group.spawn_bg(no_wait=true, () => {
      deadline.wait()
      raise ClientSessionError::Timeout
    })
    result = Some(action())
  }) catch {
    _ if self.active is None => raise Disconnected
    ClientSessionError::_ as err => raise err
    _ => raise IoFailed
  }
  if @async.is_being_cancelled() {
    @async.pause()
  }
  guard self.active is Some(_) && result is Some(value) else {
    raise Disconnected
  }
  complete = true
  value
}

///|
async fn ClientSession::write_frame(
  self : ClientSession,
  opcode : Opcode,
  payload : Bytes,
  fin~ : Bool = true,
  rsv1~ : Bool = false,
) -> Unit {
  guard !self.closed else { raise ClientSessionError::Disconnected }
  guard @util.crypto_random(4) is Some(mask) else {
    raise ClientSessionError::EntropyUnavailable
  }
  let wire = encode(
    { fin, rsv1, rsv2: false, rsv3: false, opcode, payload, },
    mask~,
  )
  self.transport.write_all(wire[:])
}

///|
/// Send one UTF-8 text message of at most 4 MiB, fragmenting across 64 KiB frames.
pub async fn ClientSession::send_text(
  self : ClientSession,
  text : StringView,
) -> Unit raise ClientSessionError {
  guard text.length() <= client_message_limit else { raise MessageLimit }
  self.send_message(Text, @utf8.encode(text))
}

///|
/// Send one binary message of at most 4 MiB, fragmenting across 64 KiB frames.
pub async fn ClientSession::send_binary(
  self : ClientSession,
  payload : Bytes,
) -> Unit raise ClientSessionError {
  self.send_message(Binary, payload)
}

///|
async fn ClientSession::send_message(
  self : ClientSession,
  opcode : Opcode,
  payload : Bytes,
) -> Unit raise ClientSessionError {
  guard payload.length() <= client_message_limit else { raise MessageLimit }
  self.operation(async fn() {
    let compressed = if self.compressed {
      compress_message(payload[:], config={ server_no_context_takeover: true, })
    } else {
      None
    }
    let wire = compressed.unwrap_or(payload)
    self.write_message_frames(opcode, wire, compressed is Some(_))
  })
}

///|
async fn ClientSession::write_message_frames(
  self : ClientSession,
  opcode : Opcode,
  payload : Bytes,
  compressed : Bool,
) -> Unit {
  if payload.length() <= default_limits.max_payload {
    self.write_frame(opcode, payload, rsv1=compressed)
    return
  }
  let mut offset = 0
  while offset < payload.length() {
    @async.pause()
    let end = (offset + default_limits.max_payload).min(payload.length())
    let kind = if offset == 0 { opcode } else { Continuation }
    self.write_frame(
      kind,
      payload[offset:end].to_owned(),
      fin=end == payload.length(),
      rsv1=offset == 0 && compressed,
    )
    offset = end
  }
}

///|
async fn ClientSession::read_frame(self : ClientSession) -> Frame {
  let pending = @buffer.from_bytes(self.pending)
  self.pending = b""
  for ;; {
    let wire = pending.to_bytes()
    let decoded = decode(wire[:], is_client=false, limits=default_limits) catch {
      err => raise ClientSessionError::Frame(err)
    }
    match decoded {
      Decoded::Frame(frame, used) => {
        guard !frame.rsv1 ||
          (self.compressed && frame.opcode is (Text | Binary)) else {
          raise ClientSessionError::UnexpectedFrame
        }
        self.pending = wire[used:].to_owned()
        return frame
      }
      NeedMore => {
        guard self.transport.read_some(max_len=8192) is Some(piece) &&
          !piece.is_empty() else {
          raise ClientSessionError::UnexpectedEof
        }
        pending.write_bytesview(piece[:])
      }
    }
  }
}

///|
let client_message_limit : Int32 = 4 * 1024 * 1024

///|
let client_frame_limit : Int32 = 1024

///|
fn client_message(
  opcode : Opcode,
  payload : Bytes,
  compressed : Bool,
) -> Message raise ClientSessionError {
  let decoded = if compressed {
    guard decompress_message(payload[:], max_out=client_message_limit)
      is Some(bytes) else {
      raise CompressionFailed
    }
    bytes
  } else {
    payload
  }
  guard opcode != Text || is_valid_utf8(decoded[:]) else { raise InvalidText }
  { opcode, payload: decoded, compressed, }
}

///|
/// Convert a payload already accepted by close_status; preserve empty payloads.
fn client_peer_close(value : Bytes) -> ClientPeerClose raise {
  if value.is_empty() {
    return { code: None, reason: "", }
  }
  let code = (value[0].to_uint().reinterpret_as_int() << 8) |
    value[1].to_uint().reinterpret_as_int()
  { code: Some(code), reason: @utf8.decode(value[2:]), }
}

///|
async fn ClientSession::accept_close(
  self : ClientSession,
  payload : Bytes,
  echo~ : Bool,
) -> Unit {
  guard close_status(payload) is CloseVerdict::Echo(value) else {
    raise ClientSessionError::UnexpectedFrame
  }
  self.observed_close = Some(client_peer_close(value))
  if echo {
    self.write_frame(Close, value)
  }
  if self.finish_tls is Some(finish) {
    finish()
  }
  self.release_transport()
}

///|
priv enum ClientReadStep {
  More
  Received(Message)
  ReceivedPong(Bytes)
  PeerClosed
}

///|
async fn ClientSession::read_step(self : ClientSession) -> ClientReadStep {
  let frame = self.read_frame()
  match frame.opcode {
    Ping => {
      self.write_frame(Pong, frame.payload)
      More
    }
    Pong => ReceivedPong(frame.payload)
    Close => {
      self.accept_close(frame.payload, echo=true)
      PeerClosed
    }
    Text | Binary => {
      guard self.fragment_kind is None else {
        raise ClientSessionError::UnexpectedFrame
      }
      if frame.fin {
        return Received(client_message(frame.opcode, frame.payload, frame.rsv1))
      }
      self.fragment_kind = Some(frame.opcode)
      self.fragment_compressed = frame.rsv1
      self.fragment_frames = 1
      self.fragment.write_bytesview(frame.payload)
      More
    }
    Continuation => {
      guard self.fragment_kind is Some(opcode) else {
        raise ClientSessionError::UnexpectedFrame
      }
      guard self.fragment_frames < client_frame_limit else {
        raise ClientSessionError::MessageLimit
      }
      self.fragment_frames += 1
      guard frame.payload.length() <=
        client_message_limit - self.fragment.length() else {
        raise ClientSessionError::MessageLimit
      }
      self.fragment.write_bytesview(frame.payload)
      if frame.fin {
        let bytes = self.fragment.to_bytes()
        self.fragment = @buffer.Buffer()
        self.fragment_kind = None
        self.fragment_frames = 0
        return Received(client_message(opcode, bytes, self.fragment_compressed))
      }
      More
    }
  }
}

///|
/// Send a Ping and wait for its matching Pong under the operation deadline.
/// Return false if the peer closes normally first. Preserve up to eight
/// completed messages (4 MiB total) for recv; exceeding that budget fails
/// with MessageLimit and aborts. No background pings or concurrent operation.
pub async fn ClientSession::ping(
  self : ClientSession,
) -> Bool raise ClientSessionError {
  self.operation(async fn() {
    guard @util.crypto_random(8) is Some(token) else {
      raise ClientSessionError::EntropyUnavailable
    }
    self.write_frame(Ping, token)
    for _ in 0..<client_frame_limit {
      match self.read_step() {
        ReceivedPong(payload) if payload == token => return true
        PeerClosed => return false
        Received(message) => {
          let size = message.payload.length()
          guard self.inbox.length() < 8 &&
            size <= client_message_limit - self.inbox_bytes else {
            raise ClientSessionError::MessageLimit
          }
          self.inbox.push(message)
          self.inbox_bytes += size
        }
        _ => ()
      }
    }
    raise ClientSessionError::MessageLimit
  })
}

///|
async fn ClientSession::read_message(self : ClientSession) -> Message? {
  for _ in 0..<client_frame_limit {
    match self.read_step() {
      Received(message) => return Some(message)
      PeerClosed => return None
      _ => ()
    }
  }
  raise ClientSessionError::MessageLimit
}

///|
/// Receive one complete text or binary message, including negotiated compression and
/// fragmented messages up to 4 MiB and 1024 data frames per message.
/// Each receive processes at most 1024 frames. Ping/Pong is
/// handled while receiving. None denotes an observed, answered peer Close;
/// transport EOF without Close is an error. A failed I/O receive releases TCP.
/// Messages queued by ping are delivered first, even if that ping observed
/// a normal peer Close; ping's false result already reports that Close.
/// An already-cancelled task leaves a queued message untouched, before any
/// I/O receive begins, so the next owner can receive it.
pub async fn ClientSession::recv(
  self : ClientSession,
) -> Message? raise ClientSessionError {
  guard self.active is None else { raise Busy }
  if !self.inbox.is_empty() {
    // No I/O operation has begun. A cancelled consumer must not remove
    // the next queued message, or abort a session another owner can use.
    if @async.is_being_cancelled() {
      @async.pause()
    }
    let message = self.inbox.remove(0)
    self.inbox_bytes -= message.payload.length()
    return Some(message)
  }
  self.operation(() => self.read_message())
}

///|
test "peer close metadata preserves an empty validated payload" {
  guard close_status(b"") is CloseVerdict::Echo(value) else {
    fail("empty close should be valid")
  }
  let close = client_peer_close(value)
  assert_eq(close.code, None)
  assert_eq(close.reason, "")
}
