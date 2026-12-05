///|
/// A WebSocket frame (RFC 6455 §5).
///
/// Shanhai owns the frame codec because the stdlib's WebSocket ties the
/// connection type to its own HTTP server. A frame codec here works with any
/// byte stream, which is what lets Shanhai's server, tests, and a proxy all
/// speak the same protocol.
pub(all) struct Frame {
  /// Final fragment flag.
  fin : Bool
  /// Reserved bits (extensions).
  rsv1 : Bool
  rsv2 : Bool
  rsv3 : Bool
  /// Operation code.
  opcode : Opcode
  /// Payload bytes (unmasked).
  payload : Bytes
}

///|
/// WebSocket operation codes (RFC 6455 §5.2).
#derive(Eq, Debug)
pub(all) enum Opcode {
  Continuation
  Text
  Binary
  Close
  Ping
  Pong
}

///|
pub fn Opcode::code(self : Opcode) -> Int32 {
  match self {
    Continuation => 0x0
    Text => 0x1
    Binary => 0x2
    Close => 0x8
    Ping => 0x9
    Pong => 0xA
  }
}

///|
pub fn Opcode::of(code : Int32) -> Opcode? {
  match code {
    0x0 => Some(Continuation)
    0x1 => Some(Text)
    0x2 => Some(Binary)
    0x8 => Some(Close)
    0x9 => Some(Ping)
    0xA => Some(Pong)
    _ => None
  }
}

///|
pub fn Opcode::is_control(self : Opcode) -> Bool {
  match self {
    Close | Ping | Pong => true
    _ => false
  }
}

///|
/// Frame codec errors.
#derive(Debug, Eq)
pub(all) suberror FrameError {
  /// The frame header was incomplete; read more bytes.
  Incomplete
  /// A reserved bit was set without an extension negotiating that bit.
  ReservedBits(Int32)
  /// The payload exceeded the configured cap.
  TooLarge(limit~ : Int32, got~ : Int64)
  /// The client masked a server frame or vice versa.
  MaskingMismatch
  /// An unknown opcode.
  BadOpcode(Int32)
  /// A control frame exceeded 125 bytes.
  ControlTooLarge(Int32)
  /// A control frame was fragmented.
  FragmentedControl
  /// The connection ended inside a frame.
  UnexpectedEof
}

///|
/// How much of a frame to decode at most.
pub struct Limits {
  /// Maximum payload bytes.
  max_payload : Int32
}

///|
pub let default_limits : Limits = { max_payload: 64 * 1024, }

///|
/// The outcome of decoding from a buffer.
pub(all) enum Decoded {
  /// A complete frame and how many bytes it consumed.
  Frame(Frame, Int32)
  /// Not enough bytes yet.
  NeedMore
}

///|
/// Decode one frame from `buf`.
///
/// `is_client` selects the masking rule: frames from a client must be masked,
/// frames from a server must not be.
pub fn decode(
  buf : BytesView,
  is_client~ : Bool,
  limits~ : Limits = default_limits,
) -> Decoded raise FrameError {
  if buf.length() < 2 {
    return NeedMore
  }
  let b0 = buf[0].to_int()
  let b1 = buf[1].to_int()
  let fin = (b0 & 0x80) != 0
  let rsv1 = (b0 & 0x40) != 0
  let rsv2 = (b0 & 0x20) != 0
  let rsv3 = (b0 & 0x10) != 0
  // RSV1 is the permessage-deflate bit; the codec preserves it and the
  // connection decides whether the extension is enabled. RSV2 and RSV3 belong
  // to extensions Shanhai does not implement, so a frame that sets either is a
  // protocol error.
  if rsv2 || rsv3 {
    raise ReservedBits(b0 & 0xF0)
  }
  let opcode = match Opcode::of(b0 & 0x0F) {
    Some(o) => o
    None => raise BadOpcode(b0 & 0x0F)
  }
  let masked = (b1 & 0x80) != 0
  // A client masks; a server does not. Reject the other direction.
  if is_client && !masked {
    raise MaskingMismatch
  }
  if !is_client && masked {
    raise MaskingMismatch
  }
  let len7 = (b1 & 0x7F).to_int64()
  let mut offset = 2
  let payload_len : Int64 = if len7 < 126 {
    len7
  } else if len7 == 126 {
    if buf.length() < offset + 2 {
      return NeedMore
    }
    let v = (buf[offset].to_uint().reinterpret_as_int() << 8) |
      buf[offset + 1].to_uint().reinterpret_as_int()
    offset = offset + 2
    v.to_int64()
  } else {
    if buf.length() < offset + 8 {
      return NeedMore
    }
    let mut v : Int64 = 0
    for i in 0..<8 {
      v = (v << 8) | buf[offset + i].to_uint().reinterpret_as_int().to_int64()
    }
    offset = offset + 8
    // RFC 6455 §5.2: the most significant bit of a 64-bit length must be 0.
    // Without this check the value can be negative and slip past the cap.
    if v < 0L {
      raise TooLarge(limit=limits.max_payload, got=0L)
    }
    v
  }
  if payload_len > limits.max_payload.to_int64() {
    raise TooLarge(limit=limits.max_payload, got=payload_len)
  }
  if opcode.is_control() {
    if payload_len > 125L {
      raise ControlTooLarge(payload_len.to_int())
    }
    if !fin {
      raise FragmentedControl
    }
  }
  let mask_len = if masked { 4 } else { 0 }
  let total = offset + mask_len + payload_len.to_int()
  if buf.length() < total {
    return NeedMore
  }
  let mask : FixedArray[Byte] = FixedArray::make(4, b'\x00')
  if masked {
    for i in 0..<4 {
      mask[i] = buf[offset + i]
    }
    offset = offset + 4
  }
  let payload = buf[offset:total].to_owned()
  let unmasked = if masked {
    let out = FixedArray::make(payload.length(), b'\x00')
    for i in 0..<payload.length() {
      out[i] = (payload[i].to_int() ^ mask[i % 4].to_int()).to_byte()
    }
    Bytes::from_array(out)
  } else {
    payload
  }
  Decoded::Frame({ fin, rsv1, rsv2, rsv3, opcode, payload: unmasked, }, total)
}

///|
/// Encode a frame. Servers must not mask; clients must.
pub fn encode(frame : Frame, mask? : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  let b0 = (if frame.fin { 0x80 } else { 0 }) |
    (if frame.rsv1 { 0x40 } else { 0 }) |
    (if frame.rsv2 { 0x20 } else { 0 }) |
    (if frame.rsv3 { 0x10 } else { 0 }) |
    frame.opcode.code()
  out.write_byte(b0.to_byte())
  let masked = mask is Some(_)
  let len = frame.payload.length()
  let b1 = if masked { 0x80 } else { 0 }
  if len < 126 {
    out.write_byte((b1 | len).to_byte())
  } else if len <= 0xFFFF {
    out.write_byte((b1 | 126).to_byte())
    out.write_byte((len >> 8).to_byte())
    out.write_byte(len.to_byte())
  } else {
    out.write_byte((b1 | 127).to_byte())
    for i in 0..<8 {
      let shift = (7 - i) * 8
      out.write_byte(((len.to_int64() >> shift) & 0xFFL).to_int().to_byte())
    }
  }
  match mask {
    Some(key) => {
      for i in 0..<4 {
        out.write_byte(key[i])
      }
      for i in 0..<len {
        out.write_byte(
          (frame.payload[i].to_int() ^ key[i % 4].to_int()).to_byte(),
        )
      }
    }
    None => out.write_bytesview(frame.payload)
  }
  out.to_bytes()
}

///|
test "encode small text frame" {
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"hi",
  }
  assert_eq(encode(f), b"\x81\x02hi")
}

///|
test "roundtrip server frame" {
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"hello",
  }
  let encoded = encode(f)
  match decode(encoded, is_client=false) {
    Decoded::Frame(decoded, used) => {
      assert_eq(decoded.opcode, Text)
      assert_eq(decoded.payload, b"hello")
      assert_eq(used, encoded.length())
    }
    Decoded::NeedMore => fail("expected a frame")
  }
}

///|
test "roundtrip client masked frame" {
  let key = b"\x01\x02\x03\x04"
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Binary,
    payload: b"payload",
  }
  let encoded = encode(f, mask=key)
  match decode(encoded, is_client=true) {
    Decoded::Frame(decoded, _) => assert_eq(decoded.payload, b"payload")
    Decoded::NeedMore => fail("expected a frame")
  }
}

///|
test "rejects unmasked client frame" {
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"x",
  }
  let r = Ok(decode(encode(f), is_client=true)) catch {
    FrameError::MaskingMismatch => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "rejects masked server frame" {
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"x",
  }
  let r = Ok(decode(encode(f, mask=b"\x01\x02\x03\x04"), is_client=false)) catch {
    FrameError::MaskingMismatch => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "extended length" {
  let payload = Bytes::from_array(FixedArray::make(200, b'a'))
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Binary,
    payload,
  }
  let encoded = encode(f)
  match decode(encoded, is_client=false) {
    Decoded::Frame(decoded, used) => {
      assert_eq(decoded.payload.length(), 200)
      assert_eq(used, encoded.length())
    }
    Decoded::NeedMore => fail("expected a frame")
  }
}

///|
test "control frame limits" {
  let payload = Bytes::from_array(FixedArray::make(126, b'x'))
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload,
  }
  let r = Ok(decode(encode(f), is_client=false)) catch {
    FrameError::ControlTooLarge(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "incomplete frame" {
  match decode(b"\x81", is_client=false) {
    Decoded::NeedMore => ()
    Decoded::Frame(_, _) => fail("expected need more")
  }
}
