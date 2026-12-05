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
  }
}

///|
/// One received message.
pub(all) struct Message {
  opcode : Opcode
  payload : Bytes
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
      let decoded = decode(view, is_client=false, limits=self.limits) catch {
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
            Text | Binary =>
              if frame.fin {
                return Some({ opcode: frame.opcode, payload: frame.payload, })
              } else {
                self.fragment_opcode = Some(frame.opcode)
                self.fragment.write_bytesview(frame.payload)
                self.check_message_size()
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
                return Some({ opcode, payload, })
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
  let combined = encode(f1) + encode(f2)
  match decode(combined, is_client=false) {
    Decoded::Frame(first, used) => {
      assert_eq(first.payload, b"he")
      match decode(combined[used:], is_client=false) {
        Decoded::Frame(second, _) => assert_eq(second.payload, b"llo")
        Decoded::NeedMore => fail("expected second frame")
      }
    }
    Decoded::NeedMore => fail("expected first frame")
  }
}
