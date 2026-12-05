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
  let buf = @buffer.Buffer()
  // Offset of the first byte not yet decoded. It survives read rounds: without
  // it, each round re-decodes the frames of the previous one and fragmented
  // payloads are appended twice.
  let mut consumed = 0
  for ;; {
    let chunk = (self.read)(8192) catch { _ => return None }
    match chunk {
      None => return None
      Some(data) => buf.write_bytesview(data)
    }
    let mut pos = consumed
    for ;; {
      let view = buf.to_bytes()[pos:]
      let decoded = decode(view, is_client=true, limits=self.limits) catch {
        FrameError::Incomplete => Decoded::NeedMore
        FrameError::MaskingMismatch =>
          raise Failure("client sent an unmasked frame")
        _err => raise Failure("frame decode failed")
      }
      match decoded {
        Decoded::NeedMore => break
        Decoded::Frame(frame, used) => {
          pos = pos + used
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
              (self.write)(encode(pong)) catch {
                _ => ()
              }
            }
            Pong => ()
            Close => {
              let reply : Frame = {
                fin: true,
                rsv1: false,
                rsv2: false,
                rsv3: false,
                opcode: Close,
                payload: frame.payload,
              }
              (self.write)(encode(reply)) catch {
                _ => ()
              }
              self.closed = true
              return None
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
                return Some(self.finish_message(frame.opcode, frame.payload))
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
                return Some(self.finish_message(opcode, payload))
              }
            }
          }
          consumed = pos
          if pos >= buf.length() {
            break
          }
        }
      }
    }
  }
}

///|
/// Assemble the final payload of a message, decompressing it when it arrived
/// compressed.
fn Conn::finish_message(
  self : Conn,
  opcode : Opcode,
  payload : Bytes,
) -> Message raise {
  let compressed = self.fragment_compressed
  self.fragment_compressed = false
  if compressed {
    let restored = decompress_message(payload, max_out=self.max_message)
    match restored {
      Some(bytes) => return { opcode, payload: bytes, compressed: true, }
      None => raise Failure("compressed message did not decompress")
    }
  }
  { opcode, payload, compressed: false, }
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
  (self.write)(encode(frame))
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
  (self.write)(encode(frame))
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
  (self.write)(encode(frame))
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
  (self.write)(encode(frame))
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
  (self.write)(encode(frame))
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
