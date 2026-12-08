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
  mut closed : Bool
  /// Cap on a reassembled message; a peer that sends fragments forever would
  /// otherwise allocate without bound.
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
  /// application task sends a message, and two interleaved frames would corrupt
  /// the wire.
  write_lock : @async.Mutex
  /// When the last Pong was received, in milliseconds since the epoch.
  mut last_pong_ms : Int64
}

///|
/// Build a connection from transport callbacks.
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
    closed: false,
    max_message,
    deflate: None,
    fragment_compressed: false,
    pending: @buffer.Buffer(),
    write_lock: @async.Mutex::Mutex(),
    last_pong_ms: @util.now_millis(),
  }
}

///|
/// Write one frame under the connection lock.
async fn Conn::write_frame(self : Conn, frame : Frame) -> Unit {
  self.write_lock.acquire()
  defer self.write_lock.release()
  (self.write)(encode(frame)) catch {
    _ => ()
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
/// Read one complete application message, answering control frames internally.
///
/// Ping is answered with Pong; Close ends the connection (after echoing the
/// close frame). Returns `None` when the peer closes.
pub async fn Conn::recv(self : Conn) -> Message? {
  if self.closed {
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
  while !done {
    // Parse everything already buffered before reading more, so a message that
    // arrived with the previous read is returned without blocking.
    let mut pos = consumed
    let mut need_more = false
    while !need_more {
      let view = buf.to_bytes()[pos:]
      let decoded = decode(view, is_client=true, limits=self.limits) catch {
        FrameError::Incomplete => Decoded::NeedMore
        FrameError::MaskingMismatch =>
          raise Failure("client sent an unmasked frame")
        _err => raise Failure("frame decode failed")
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
              self.write_frame(pong)
            }
            Pong => self.last_pong_ms = @util.now_millis()
            Close =>
              // RFC 6455 §7.1.6: a close payload is a 2-byte code plus an
              // optional UTF-8 reason. An empty payload is legal; one byte is
              // not. A reserved code (1005/1006/1015) must never be echoed, and
              // an invalid reason makes the frame a protocol error.
              match close_status(frame.payload) {
                CloseVerdict::Echo(payload) => {
                  let reply : Frame = {
                    fin: true,
                    rsv1: false,
                    rsv2: false,
                    rsv3: false,
                    opcode: Close,
                    payload,
                  }
                  self.write_frame(reply)
                  self.closed = true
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
    if done {
      break
    }
    let chunk = (self.read)(8192) catch { _ => break }
    match chunk {
      None => break
      Some(data) => buf.write_bytesview(data)
    }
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
/// Send a Close frame with `code` and mark the connection closed.
///
/// Used when the peer's input is a protocol error: the close code tells the peer
/// which rule it broke, which is what the spec requires instead of a silent
/// disconnect.
async fn Conn::fail(self : Conn, code : Int32) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Close,
    payload: close_payload(code),
  }
  self.write_frame(frame)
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
fn Conn::check_message_size(self : Conn) -> Unit raise {
  if self.fragment.length() > self.max_message {
    raise Failure(
      "websocket message exceeds \{self.max_message} bytes across fragments",
    )
  }
}

///|
/// Send a text message.
pub async fn Conn::send_text(self : Conn, text : StringView) -> Unit {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: @utf8.encode(text),
  }
  self.write_frame(frame)
}

///|
/// Send a binary message.
pub async fn Conn::send_binary(self : Conn, data : BytesView) -> Unit {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Binary,
    payload: data.to_owned(),
  }
  self.write_frame(frame)
}

///|
/// Send a ping.
pub async fn Conn::ping(self : Conn) -> Unit {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload: b"",
  }
  self.write_frame(frame)
}

///|
/// Send a close frame with the standard 1000 (normal) status.
pub async fn Conn::close(self : Conn) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Close,
    payload: b"\x03\xe8",
  }
  self.write_frame(frame)
}

///|
/// Ping the peer every `interval_ms` and close with 1001 (going away) if no
/// Pong arrives within two intervals.
///
/// Run this in its own task alongside `recv`: a connection that dies silently
/// (a half-open TCP socket behind a NAT) is otherwise never noticed.
pub async fn Conn::keepalive(
  self : Conn,
  interval_ms~ : Int32 = 30_000,
) -> Unit {
  for ;; {
    if self.closed {
      return
    }
    self.ping()
    @async.sleep(interval_ms)
    if self.closed {
      return
    }
    if @util.now_millis() - self.last_pong_ms > interval_ms.to_int64() * 2L {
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
  self.write_frame(frame)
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
