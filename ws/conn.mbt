///|
/// A WebSocket connection over an async byte stream.
///
/// The connection owns the protocol state: fragmentation assembly, control
/// frame dispatch, and close semantics. Frames are read and written through
/// two callbacks so the same code works over TCP, TLS, or an in-memory pipe in
/// tests.
pub(all) struct Conn {
  read : async (Int32) -> Bytes?
  write : async (Bytes) -> Unit
  limits : Limits
  /// Partial message being assembled across `Continuation` frames.
  mut fragment : @buffer.Buffer
  mut fragment_opcode : Opcode?
  /// The close handshake state (RFC 6455 §7.1.1–§7.1.4).
  mut close_state : CloseState
  /// Maximum incoming message bytes, independently of the frame cap.
  /// Fragment assembly and decompression are also bounded.
  max_message : Int32
  /// `permessage-deflate` when the handshake negotiated it.
  mut deflate : PerMessageDeflate?
  /// Whether the message being assembled began with RSV1 set.
  mut fragment_compressed : Bool
  /// Bytes read from the transport but not yet decoded into a message.
  ///
  /// A TCP read often carries more than one frame (or the start of the next
  /// message). Discarding the remainder would lose it, so it is kept here and
  /// parsed before the next transport read.
  mut pending : @buffer.Buffer
  /// Serializes writes: a server may answer a ping from the read loop while an
  /// application task sends a message. An outgoing fragmented message holds
  /// the same lock through its last fragment so data messages never interleave.
  write_lock : @async.Mutex
  /// When the last matching Pong was received, in milliseconds since the epoch.
  mut last_pong_ms : Int64
  /// The sequence number carried by the last Ping sent. A Pong only counts as a
  /// liveness signal when its payload echoes this number (RFC 6455 §5.5.3).
  mut ping_seq : Int32
  /// The sequence awaiting a matching Pong, or `None` when none is outstanding.
  mut awaiting_pong : Int32?
}

///|
/// The close handshake state (RFC 6455 §7.1.1–§7.1.4).
///
/// A boolean cannot express the handshake: after sending a Close the endpoint is
/// *closing* — no more data frames may be sent — but the connection is not
/// *closed* until the peer's Close arrives. Each state has different write
/// rules, so the type says which one applies.
#derive(Eq, Debug)
pub(all) enum CloseState {
  /// No Close frame has been sent or received; data frames may flow.
  Open
  /// The close handshake has actually started: a local Close is being sent
  /// or was sent, or a peer Close was received and its reply is owed.
  Closing
  /// The handshake completed or the transport was retired abnormally; no
  /// further frame may be started (an in-flight callback cannot be recalled).
  Closed
}

///|
/// Whether a frame reached the transport.
///
/// `write` is a callback that may raise on a broken socket; without an outcome
/// a sender could not tell a delivered message from a dropped one. `send_*`
/// keeps its 1.x `Unit` signature; `try_send_*` reports this instead.
#derive(Eq, Debug)
pub(all) enum SendOutcome {
  /// All frames of the encoded message were handed to the transport.
  Sent
  /// The connection is closing/closed, or the transport raised. Stop sending.
  Disconnected
}

///|
/// Build a connection from transport callbacks. The receive-side max_message
/// cap applies to a complete uncompressed message whether sent in one frame
/// or several, independently of the per-frame limits.
pub fn Conn::new(
  read~ : async (Int32) -> Bytes?,
  write~ : async (Bytes) -> Unit,
  limits~ : Limits = default_limits,
  max_message~ : Int32 = 4 * 1024 * 1024,
) -> Conn {
  {
    read,
    write,
    limits,
    fragment: @buffer.Buffer(),
    fragment_opcode: None,
    close_state: Open,
    max_message,
    deflate: None,
    fragment_compressed: false,
    pending: @buffer.Buffer(),
    write_lock: @async.Mutex::Mutex(),
    last_pong_ms: @util.now_millis(),
    ping_seq: 0,
    awaiting_pong: None,
  }
}

///|
/// The current close-handshake state.
pub fn Conn::state(self : Conn) -> CloseState {
  self.close_state
}

///|
/// Write one frame under the connection lock, raising when the transport fails.
async fn Conn::write_frame(
  self : Conn,
  frame : Frame,
  finish_close~ : Bool = false,
) -> Unit {
  self.write_lock.acquire()
  defer {
    // The final peer-initiated Close settles the state before making the
    // writer available to any waiting control frame.
    if finish_close {
      self.close_state = Closed
    }
    self.write_lock.release()
  }
  // An abnormal retirement or completed handshake may occur while a
  // control writer waits. Closed refuses every new transport write.
  if self.close_state is Closed ||
    (frame.opcode is Ping && self.close_state != Open) {
    return
  }
  (self.write)(encode(frame))
}

///|
/// Write one frame, discarding a transport failure.
///
/// Used only for frames whose delivery is best-effort: a Pong answer while the
/// peer is already gone, or the owed reply to a peer-initiated Close.
/// Application data goes through `try_write_message` so the failure is
/// visible.
async fn Conn::write_frame_quiet(
  self : Conn,
  frame : Frame,
  finish_close~ : Bool = false,
) -> Unit {
  self.write_frame(frame, finish_close~) catch {
    _ => if @async.is_being_cancelled() { @async.pause() }
  }
}

///|
/// One received message.
pub(all) struct Message {
  opcode : Opcode
  payload : Bytes
  /// Whether the message arrived compressed (`permessage-deflate`, RSV1).
  compressed : Bool
}

///|
/// The message payload as text, or `None` when it is not valid UTF-8.
///
/// `recv` already rejects a Text message whose bytes are not UTF-8 with a 1007
/// close (RFC 6455 §5.6), so for a Text message this is always `Some`. A Binary
/// message is never validated, so a binary payload that happens to be valid
/// UTF-8 decodes to `Some`; use `opcode` (or `bytes`) when the distinction
/// matters.
pub fn Message::text(self : Message) -> String? {
  Some(@utf8.decode(self.payload)) catch {
    _ => None
  }
}

///|
/// The message payload as bytes, whatever the opcode.
///
/// A `Bytes` is immutable and the payload is never shared with the transport
/// buffer, so this is a plain accessor rather than a copy.
pub fn Message::bytes(self : Message) -> Bytes {
  self.payload
}

///|
/// Read one complete application message, answering control frames internally.
///
/// Ping is answered with Pong; a valid Close ends the connection. If the
/// peer initiated the handshake, echo its Close once; if already closing,
/// the received Close completes the exchange without another frame.
/// Returns `None` when the peer closes.
pub async fn Conn::recv(self : Conn) -> Message? {
  if self.close_state is Closed {
    return None
  }
  // Start with bytes a previous call read but did not decode: a TCP segment
  // commonly carries more than one frame, and the remainder must not be lost.
  let buf = @buffer.Buffer()
  buf.write_bytesview(self.pending.to_bytes())
  self.pending = @buffer.Buffer()
  // Offset of the first byte not yet decoded. It survives read rounds: without
  // it, each round re-decodes the frames of the previous one and fragmented
  // payloads are appended twice.
  let mut consumed = 0
  let mut result : Message? = None
  let mut done = false
  while !done && self.close_state != Closed {
    // Parse everything already buffered before reading more, so a message that
    // arrived with the previous read is returned without blocking.
    let mut pos = consumed
    let mut need_more = false
    while !need_more && self.close_state != Closed {
      let view = buf.to_bytes()[pos:]
      let decoded = decode(view, is_client=true, limits=self.limits) catch {
        FrameError::Incomplete => Decoded::NeedMore
        // RFC 6455 §7.4.1: a frame that violates the framing rules is a
        // protocol error (1002); a payload over the limit is "message too big"
        // (1009). The peer must be told which rule it broke, so the connection
        // fails with the matching close code instead of closing normally.
        FrameError::TooLarge(..) => {
          self.fail(1009)
          raise Failure("frame exceeds the payload limit")
        }
        FrameError::MaskingMismatch => {
          self.fail(1002)
          raise Failure("client sent an unmasked frame")
        }
        FrameError::ReservedBits(_) => {
          self.fail(1002)
          raise Failure("reserved bit set without an extension")
        }
        FrameError::BadOpcode(_) => {
          self.fail(1002)
          raise Failure("unknown opcode")
        }
        FrameError::ControlTooLarge(_) => {
          self.fail(1002)
          raise Failure("control frame payload over 125 bytes")
        }
        FrameError::FragmentedControl => {
          self.fail(1002)
          raise Failure("fragmented control frame")
        }
        FrameError::UnexpectedEof => {
          self.fail(1002)
          raise Failure("connection ended inside a frame")
        }
      }
      match decoded {
        Decoded::NeedMore => need_more = true
        Decoded::Frame(frame, used) => {
          pos = pos + used
          consumed = pos
          match frame.opcode {
            Ping => {
              let pong : Frame = {
                fin: true,
                rsv1: false,
                rsv2: false,
                rsv3: false,
                opcode: Pong,
                payload: frame.payload,
              }
              // Best-effort: a Pong has no delivery guarantee of its own, and a
              // failed answer surfaces on the next application send.
              self.write_frame_quiet(pong)
            }
            Pong =>
              // RFC 6455 §5.5.3: a Pong carries back the Ping's application
              // data, so only the Pong that answers the outstanding Ping proves
              // the peer is alive. An unsolicited or stale Pong must not reset
              // the liveness clock, or a peer could stay "alive" without ever
              // answering.
              match self.awaiting_pong {
                Some(seq) =>
                  if pong_echoes(frame.payload, seq) {
                    self.awaiting_pong = None
                    self.last_pong_ms = @util.now_millis()
                  }
                None => ()
              }
            Close =>
              // RFC 6455 §7.1.6: a close payload is a 2-byte code plus an
              // optional UTF-8 reason. An empty payload is legal; one byte is
              // not. A reserved code (1005/1006/1015) must never be echoed, and
              // an invalid reason makes the frame a protocol error.
              match close_status(frame.payload) {
                CloseVerdict::Echo(payload) => {
                  self.finish_peer_close(payload)
                  done = true
                  need_more = true
                }
                CloseVerdict::Bad => {
                  self.fail(1002)
                  done = true
                  need_more = true
                }
              }
            Text | Binary => {
              // RSV1 marks a compressed message, and per RFC 7692 it may only
              // appear on the first frame of a message. A control frame with
              // RSV1 is a protocol error and is caught by the control path.
              if frame.rsv1 {
                if self.deflate is Some(_) {
                  self.fragment_compressed = true
                } else {
                  self.fail(1002)
                  raise Failure(
                    "RSV1 set but permessage-deflate is not enabled",
                  )
                }
              }
              if frame.fin {
                result = Some(self.finish_message(frame.opcode, frame.payload))
                done = true
                need_more = true
              } else {
                self.fragment_opcode = Some(frame.opcode)
                self.fragment.write_bytesview(frame.payload)
                self.check_message_size()
              }
            }
            Continuation => {
              // A continuation with nothing to continue is a protocol error; a
              // peer should not be able to steer an arbitrary payload into a
              // message nobody started.
              guard self.fragment_opcode is Some(_) else {
                self.fail(1002)
                raise Failure("continuation frame without a started message")
              }
              self.fragment.write_bytesview(frame.payload)
              self.check_message_size()
              if frame.fin {
                let opcode = self.fragment_opcode.unwrap_or(Text)
                let payload = self.fragment.to_bytes()
                self.fragment = @buffer.Buffer()
                self.fragment_opcode = None
                result = Some(self.finish_message(opcode, payload))
                done = true
                need_more = true
              }
            }
          }
          if pos >= buf.length() {
            need_more = true
          }
        }
      }
    }
    if done || self.close_state is Closed {
      break
    }
    // During the bounded close grace even an immediately returning reader
    // must let the cooperative deadline or shutdown cancellation run.
    if self.close_state is Closing {
      @async.pause()
      if self.close_state is Closed {
        break
      }
    }
    let chunk = (self.read)(8192) catch { _ => break }
    match chunk {
      None => break
      Some(data) => buf.write_bytesview(data)
    }
  }
  // A different task may have retired the connection during a read or a
  // suspended control write. Do not dispatch or retain further peer data.
  if self.close_state is Closed {
    return None
  }
  // Preserve whatever was read but not decoded; the next call starts there.
  let rest = buf.to_bytes()[consumed:]
  let fresh = @buffer.Buffer()
  fresh.write_bytesview(rest)
  self.pending = fresh
  result
}

///|
/// Assemble the final payload of a message, decompressing it when it arrived
/// compressed.
///
/// A Text message is validated as UTF-8 here, after assembly and decompression:
/// a fragmented message can only be checked once every fragment is present, and
/// the spec requires the connection to fail with 1007 rather than deliver
/// invalid text (RFC 6455 §5.6). Binary messages are not validated.
async fn Conn::finish_message(
  self : Conn,
  opcode : Opcode,
  payload : Bytes,
) -> Message {
  let compressed = self.fragment_compressed
  self.fragment_compressed = false
  // Fragment assembly already enforces this limit; a complete uncompressed
  // frame must not bypass a smaller, application-selected message cap.
  if !compressed && payload.length() > self.max_message {
    self.fail(1009)
    raise Failure("websocket message exceeds \{self.max_message} bytes")
  }
  let payload = if compressed {
    match decompress_message(payload, max_out=self.max_message) {
      Some(bytes) => bytes
      None => {
        self.fail(1007)
        raise Failure("compressed message did not decompress")
      }
    }
  } else {
    payload
  }
  if opcode is Text && !is_valid_utf8(payload) {
    self.fail(1007)
    raise Failure("text message is not valid UTF-8")
  }
  { opcode, payload, compressed, }
}

///|
/// Send a Close frame with `code` and begin the close handshake.
///
/// Used when the peer's input is a protocol error: the close code tells the peer
/// which rule it broke, which is what the spec requires instead of a silent
/// disconnect. The state moves to `Closing`; only the peer's Close (or a
/// transport failure) moves it to `Closed`.
async fn Conn::fail(self : Conn, code : Int32) -> Unit {
  self.start_local_close(close_payload(code))
}

///|
/// Whether a Pong payload echoes the Ping sequence number.
///
/// The Ping payload is the 4-byte big-endian sequence; a peer must send it back
/// unchanged (RFC 6455 §5.5.3). A Pong with any other payload is not an answer
/// to the outstanding Ping.
fn pong_echoes(payload : Bytes, seq : Int32) -> Bool {
  if payload.length() != 4 {
    return false
  }
  let echoed = (payload[0].to_uint().reinterpret_as_int() << 24) |
    (payload[1].to_uint().reinterpret_as_int() << 16) |
    (payload[2].to_uint().reinterpret_as_int() << 8) |
    payload[3].to_uint().reinterpret_as_int()
  echoed == seq
}

///|
/// A 4-byte big-endian Ping payload carrying `seq`.
fn ping_payload(seq : Int32) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  out[0] = ((seq >> 24) & 0xFF).to_byte()
  out[1] = ((seq >> 16) & 0xFF).to_byte()
  out[2] = ((seq >> 8) & 0xFF).to_byte()
  out[3] = (seq & 0xFF).to_byte()
  Bytes::from_array(out)
}

///|
/// A 2-byte big-endian close payload.
fn close_payload(code : Int32) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(2, b'\x00')
  out[0] = ((code >> 8) & 0xFF).to_byte()
  out[1] = (code & 0xFF).to_byte()
  Bytes::from_array(out)
}

///|
/// The verdict on a received Close payload.
priv enum CloseVerdict {
  /// Echo this payload back.
  Echo(Bytes)
  /// Answer with 1002 (protocol error) and close.
  Bad
}

///|
/// Validate a received Close payload (RFC 6455 §5.5.1, §7.1.6).
///
/// An empty payload is fine. A 1-byte payload is malformed. A 2-byte code must be
/// one an endpoint may send: 1005, 1006, and 1015 are reserved for local use and
/// are never legal on the wire, and the application range is 3000–4999. A reason
/// after the code must be valid UTF-8.
fn close_status(payload : Bytes) -> CloseVerdict {
  if payload.length() == 0 {
    return CloseVerdict::Echo(payload)
  }
  if payload.length() == 1 {
    return CloseVerdict::Bad
  }
  let code = (payload[0].to_uint().reinterpret_as_int() << 8) |
    payload[1].to_uint().reinterpret_as_int()
  let code_ok = match code {
    1000..<=1003 | 1007..<=1014 => true
    3000..<=4999 => true
    _ => false
  }
  if !code_ok {
    return CloseVerdict::Bad
  }
  if !is_valid_utf8(payload[2:]) {
    return CloseVerdict::Bad
  }
  CloseVerdict::Echo(payload)
}

///|
/// Whether `bytes` is well-formed UTF-8 (RFC 3629).
///
/// Written here rather than reusing a decoder so a rejection cannot be confused
/// with a replacement-character decode: overlong forms, surrogates, and
/// truncated sequences must all fail, not become U+FFFD.
fn is_valid_utf8(bytes : BytesView) -> Bool {
  let mut i = 0
  let n = bytes.length()
  while i < n {
    let b0 = bytes[i].to_uint().reinterpret_as_int()
    if b0 < 0x80 {
      i = i + 1
      continue
    }
    let (need, min) = if b0 >= 0xC2 && b0 <= 0xDF {
      (1, 0x80)
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      (2, 0x800)
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      (3, 0x10000)
    } else {
      // 0x80–0xC1 are continuation bytes or overlong leads; 0xF5+ is out of
      // range for Unicode scalar values.
      return false
    }
    if i + need >= n {
      return false
    }
    let mut cp = b0 & (0x3F >> need)
    let mut j = 1
    while j <= need {
      let b = bytes[i + j].to_uint().reinterpret_as_int()
      if b < 0x80 || b > 0xBF {
        return false
      }
      cp = (cp << 6) | (b & 0x3F)
      j = j + 1
    }
    if cp < min {
      return false
    }
    if cp >= 0xD800 && cp <= 0xDFFF {
      return false
    }
    if cp > 0x10FFFF {
      return false
    }
    i = i + need + 1
  }
  true
}

///|
/// Reject a fragmented message that grew past the cap.
///
/// RFC 6455 §7.4.1: a message larger than the endpoint is willing to process is
/// a 1009 close, not a bare failure.
async fn Conn::check_message_size(self : Conn) -> Unit {
  if self.fragment.length() > self.max_message {
    self.fail(1009)
    raise Failure(
      "websocket message exceeds \{self.max_message} bytes across fragments",
    )
  }
}

///|
/// Send a text message in frames of at most the default 64 KiB payload.
///
/// Keeps the 1.x `Unit` signature. A transport failure is not raised here (an
/// existing handler must keep compiling and running); use `try_send_text` when
/// the caller needs to know whether the message reached the peer.
pub async fn Conn::send_text(self : Conn, text : StringView) -> Unit {
  ignore(self.try_send_text(text))
}

///|
/// Send a text message and report whether it reached the transport.
///
/// Reports `Disconnected` when the close handshake has started or the transport
/// raises, so a producer can stop instead of writing into a dead connection.
pub async fn Conn::try_send_text(self : Conn, text : StringView) -> SendOutcome {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: @utf8.encode(text),
  }
  self.try_write_message(frame)
}

///|
/// Send a binary message in frames of at most the default 64 KiB payload.
///
/// Keeps the 1.x `Unit` signature; see `try_send_binary` for the outcome.
pub async fn Conn::send_binary(self : Conn, data : BytesView) -> Unit {
  ignore(self.try_send_binary(data))
}

///|
/// Send a binary message and report whether it reached the transport.
pub async fn Conn::try_send_binary(
  self : Conn,
  data : BytesView,
) -> SendOutcome {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Binary,
    payload: data.to_owned(),
  }
  self.try_write_message(frame)
}

///|
/// Send a ping carrying a fresh sequence number.
///
/// The payload is the 4-byte big-endian sequence, which the peer must echo in
/// its Pong (RFC 6455 §5.5.3). The Pong is only accepted as an answer when it
/// echoes this number, so a stale Pong cannot keep a dead connection alive.
pub async fn Conn::ping(self : Conn) -> Unit {
  if self.close_state != Open {
    return
  }
  self.ping_seq = self.ping_seq + 1
  let seq = self.ping_seq
  self.awaiting_pong = Some(seq)
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload: ping_payload(seq),
  }
  // A Ping is best-effort like a Pong: the keepalive loop notices a dead
  // transport on the next Pong deadline and fails the connection then.
  self.write_frame_quiet(frame)
}

///|
/// Send a close frame with the standard 1000 (normal) status and enter the
/// closing state.
///
/// RFC 6455 §7.1.2: the endpoint is *closing* until the peer's Close arrives;
/// `recv` performs that step and moves the state to `Closed`. A local Close
/// waiting to acquire the writer has not started the handshake. Cancelling
/// that wait leaves Open, and data frames queued after a Close cannot pass
/// the FIFO writer once Closing begins.
pub async fn Conn::close(self : Conn) -> Unit {
  self.start_local_close(b"\x03\xe8")
}

///|
/// Ping a responsive peer every `interval_ms` and close with 1001 (going
/// away) if the matching Pong does not arrive within two intervals.
/// If the first interval expires without a reply, wait one more without
/// replacing the outstanding Ping. A matching Pong permits the next Ping
/// at the next tick. Run this in its own task alongside `recv`.
pub async fn Conn::keepalive(
  self : Conn,
  interval_ms~ : Int32 = 30_000,
) -> Unit {
  while self.close_state is Open {
    self.ping()
    // Keep the same token outstanding for both ticks. Separate sleeps
    // avoid overflowing a caller-supplied large interval.
    for _ in 0..<2 {
      @async.sleep(interval_ms)
      guard self.close_state is Open else { return }
      if self.awaiting_pong is None {
        break
      }
    }
    if self.awaiting_pong is Some(_) {
      self.fail(1001)
      return
    }
  }
}

// ---------------------------------------------------------------------------
// permessage-deflate
// ---------------------------------------------------------------------------

///|
/// Enable `permessage-deflate` on this connection.
///
/// The setting must match the `Sec-WebSocket-Extensions` the handshake response
/// echoed. Inbound messages with RSV1 set are decompressed; outbound messages
/// are compressed when that makes them smaller (`send_text_compressed`).
pub fn Conn::enable_deflate(self : Conn, config~ : PerMessageDeflate) -> Unit {
  self.deflate = Some(config)
}

///|
/// Whether a message was sent with RSV1 (compressed).
///
/// The decoder reports the bit on the first frame; a fragmented compressed
/// message carries it on the first frame only, which is what the RFC specifies.
pub fn Message::is_compressed(self : Message) -> Bool {
  self.compressed
}

///|
/// Send a text message, compressing it when `permessage-deflate` is enabled and
/// shrinking it.
///
/// A message that does not shrink is sent plain, with RSV1 clear, so the peer
/// decodes it without the extension path.
pub async fn Conn::send_text_compressed(self : Conn, text : StringView) -> Unit {
  ignore(self.try_send_text_compressed(text))
}

///|
/// Send a compressed-capable text message and report whether it was delivered.
pub async fn Conn::try_send_text_compressed(
  self : Conn,
  text : StringView,
) -> SendOutcome {
  let bytes = @utf8.encode(text)
  let (payload, compressed) = match self.deflate {
    Some(config) =>
      match compress_message(bytes, config~) {
        Some(smaller) => (smaller, true)
        None => (bytes, false)
      }
    None => (bytes, false)
  }
  let frame : Frame = {
    fin: true,
    rsv1: compressed,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload,
  }
  self.try_write_message(frame)
}

///|
test "frame assembly across continuations" {
  // Build a fragmented text message and feed it through the decoder directly.
  let f1 : Frame = {
    fin: false,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"he",
  }
  let f2 : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Continuation,
    payload: b"llo",
  }
  let combined = encode(f1, mask=b"\x01\x02\x03\x04") +
    encode(f2, mask=b"\x01\x02\x03\x04")
  match decode(combined, is_client=true) {
    Decoded::Frame(first, used) => {
      assert_eq(first.payload, b"he")
      match decode(combined[used:], is_client=true) {
        Decoded::Frame(second, _) => assert_eq(second.payload, b"llo")
        Decoded::NeedMore => fail("expected second frame")
      }
    }
    Decoded::NeedMore => fail("expected first frame")
  }
}
