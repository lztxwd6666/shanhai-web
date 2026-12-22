///|
/// An owned native WebSocket session. Compression is explicit.
/// Each operation has a deadline; an application owns one operation at a
/// time. Abort releases the transport without a close handshake.
pub struct ClientSession {
  priv transport : &@server.Transport
  priv timeout_ms : Int32
  priv finish_tls : (async () -> Unit)?
  priv compressed : Bool
  priv mut pending : Bytes
  priv mut closed : Bool
  priv mut busy : Bool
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
  CompressionUnavailable
  CompressionFailed
  IoFailed
}

///|
/// Connect directly to an explicit DNS or IPv4 host and port using plaintext
/// WebSocket (ws://). The target is an encoded origin-form path and query.
/// No TLS, proxy, redirects, subprotocols, extension negotiation or reconnect.
/// A single deadline covers TCP setup and the opening handshake.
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
  )
}

///|
/// Open a direct verified WebSocket session over TLS (wss://) to a DNS
/// hostname, using system roots or an explicit PEM trust file. No ALPN
/// offer, unverified option, proxy, redirect or plaintext fallback.
pub async fn ClientSession::connect_tls(
  host : StringView,
  port~ : UInt16 = 443,
  target~ : StringView = "/",
  timeout_ms~ : Int32 = 5000,
  ca_file? : String,
) -> ClientSession raise ClientSessionError {
  open_client_session(
    host,
    port,
    target,
    timeout_ms,
    () => dial_ws_tls(host, port, timeout_ms, ca_file),
    compressed=false,
  )
}

///|
/// Open an owned WebSocket session requiring both no-context-takeover
/// permessage-deflate flags. Specify secure=true for verified WSS or
/// secure=false for a trusted plaintext WS endpoint. No silent fallback
/// if the provider or negotiated parameters are unavailable.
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
  )
}

///|
async fn dial_ws_plain(
  host : StringView,
  port : UInt16,
  timeout_ms : Int32,
) -> (&@server.Transport, (async () -> Unit)?) raise ClientSessionError {
  let transport : &@server.Transport = @server.TcpTransport::connect_host_once(
    host,
    port~,
    timeout_ms~,
  ) catch {
    @server.TcpConnectError::Timeout => raise ClientSessionError::Timeout
    err => raise ClientSessionError::Connect(err)
  }
  (transport, None)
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
) -> ClientSession raise ClientSessionError {
  guard timeout_ms > 0 else { raise InvalidDeadline }
  guard port != 0 &&
    !host.contains(":") &&
    !host.has_prefix("[") &&
    @http.normalize_host(host) is Some(_) &&
    valid_client_opening_target(target) else {
    raise InvalidEndpoint
  }
  let authority = "\{host}:\{port}"
  let mut owned : &@server.Transport? = None
  defer (if owned is Some(transport) { transport.close() })
  let session = @async.with_timeout(
    timeout_ms,
    async fn() {
      let (transport, finish_tls) = dial()
      owned = Some(transport)
      let opening = exchange_opening_mode(
        authority,
        target,
        bytes => transport.write_all(bytes[:]),
        limit => transport.read_some(max_len=limit),
        timeout_ms,
        compressed~,
      ) catch {
        ClientOpeningExchangeError::Timeout => raise ClientSessionError::Timeout
        err => raise ClientSessionError::Opening(err)
      }
      {
        transport,
        timeout_ms,
        finish_tls,
        compressed,
        pending: opening.unread,
        closed: false,
        busy: false,
      }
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
/// Release the owned connection immediately, without TLS shutdown. Safe to call
/// after normal close.
pub fn ClientSession::abort(self : ClientSession) -> Unit {
  if !self.closed {
    self.closed = true
    self.pending = b""
    self.transport.close()
  }
}

///|
async fn[T] ClientSession::operation(
  self : ClientSession,
  action : async () -> T,
) -> T raise ClientSessionError {
  guard !self.closed else { raise Disconnected }
  guard !self.busy else { raise Busy }
  self.busy = true
  let mut complete = false
  defer {
    self.busy = false
    if !complete {
      self.abort()
    }
  }
  let result = @async.with_timeout(
    self.timeout_ms,
    action,
    error=ClientSessionError::Timeout,
  ) catch {
    ClientSessionError::_ as err => raise err
    _ => raise IoFailed
  }
  if @async.is_being_cancelled() {
    @async.pause()
  }
  complete = true
  result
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
async fn ClientSession::accept_close(
  self : ClientSession,
  payload : Bytes,
  echo~ : Bool,
) -> Unit {
  guard close_status(payload) is CloseVerdict::Echo(value) else {
    raise ClientSessionError::UnexpectedFrame
  }
  if echo {
    self.write_frame(Close, value)
  }
  if self.finish_tls is Some(finish) {
    finish()
  }
  self.abort()
}

///|
async fn ClientSession::read_message(self : ClientSession) -> Message? {
  let fragment = @buffer.Buffer()
  let mut kind : Opcode? = None
  let mut compressed = false
  for _ in 0..<client_frame_limit {
    let frame = self.read_frame()
    match frame.opcode {
      Ping => self.write_frame(Pong, frame.payload)
      Pong => ()
      Close => {
        self.accept_close(frame.payload, echo=true)
        return None
      }
      Text | Binary => {
        guard kind is None else { raise ClientSessionError::UnexpectedFrame }
        if frame.fin {
          return Some(client_message(frame.opcode, frame.payload, frame.rsv1))
        }
        kind = Some(frame.opcode)
        compressed = frame.rsv1
        fragment.write_bytesview(frame.payload)
      }
      Continuation => {
        guard kind is Some(opcode) else {
          raise ClientSessionError::UnexpectedFrame
        }
        guard frame.payload.length() <= client_message_limit - fragment.length() else {
          raise ClientSessionError::MessageLimit
        }
        fragment.write_bytesview(frame.payload)
        if frame.fin {
          return Some(client_message(opcode, fragment.to_bytes(), compressed))
        }
      }
    }
  }
  raise ClientSessionError::MessageLimit
}

///|
/// Receive one complete text or binary message, including negotiated compression and
/// fragmented messages up to 4 MiB and 1024 frames per receive. Ping/Pong is
/// handled while receiving. None denotes an observed, answered peer Close;
/// transport EOF without Close is an error. Any failed receive releases TCP.
pub async fn ClientSession::recv(
  self : ClientSession,
) -> Message? raise ClientSessionError {
  self.operation(() => self.read_message())
}

///|
/// Send normal Close 1000 and wait for the peer's Close within the deadline.
/// A verified TLS session also shuts down TLS before freeing the connection.
/// A session already closed by the peer or aborted is left alone.
pub async fn ClientSession::close(
  self : ClientSession,
) -> Unit raise ClientSessionError {
  if self.closed {
    return
  }
  self.operation(async fn() {
    self.write_frame(Close, b"\x03\xe8")
    for _ in 0..<client_frame_limit {
      let frame = self.read_frame()
      match frame.opcode {
        Close => {
          self.accept_close(frame.payload, echo=false)
          return
        }
        Ping => self.write_frame(Pong, frame.payload)
        _ => () // Discard pending application data during normal close.
      }
    }
    raise ClientSessionError::MessageLimit
  })
}
