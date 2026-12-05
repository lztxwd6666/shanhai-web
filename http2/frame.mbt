///|
/// HTTP/2 frame types (RFC 9113 §6, formerly RFC 7540).
#derive(Eq, Debug)
pub(all) enum FrameType {
  Data
  Headers
  Priority
  RstStream
  Settings
  PushPromise
  Ping
  Goaway
  WindowUpdate
  Continuation
  /// An extension frame: the type byte is preserved so it can be skipped.
  Unknown(Int32)
}

///|
pub fn FrameType::code(self : FrameType) -> Int32 {
  match self {
    Data => 0
    Headers => 1
    Priority => 2
    RstStream => 3
    Settings => 4
    PushPromise => 5
    Ping => 6
    Goaway => 7
    WindowUpdate => 8
    Continuation => 9
    Unknown(n) => n
  }
}

///|
pub fn FrameType::of(code : Int32) -> FrameType {
  match code {
    0 => Data
    1 => Headers
    2 => Priority
    3 => RstStream
    4 => Settings
    5 => PushPromise
    6 => Ping
    7 => Goaway
    8 => WindowUpdate
    9 => Continuation
    n => Unknown(n)
  }
}

///|
/// The 9-byte fixed header every frame starts with.
pub(all) struct FrameHeader {
  length : Int32
  kind : FrameType
  flags : Int32
  /// The stream this frame belongs to; 0 for connection-level frames.
  stream_id : Int32
}

///|
/// Frame flag bits.
pub fn flag_end_stream() -> Int32 {
  0x1
}

///|
pub fn flag_ack() -> Int32 {
  0x1
}

///|
pub fn flag_end_headers() -> Int32 {
  0x4
}

///|
pub fn flag_padded() -> Int32 {
  0x8
}

///|
pub fn flag_priority() -> Int32 {
  0x20
}

///|
/// The protocol default for `SETTINGS_MAX_FRAME_SIZE`. RFC 9113 §6.5.2 says a
/// value below this is invalid, so it is also the smallest a peer may send.
/// (2^14, not 2^14 - 1: the RFC's wording is exact and clients enforce it.)
pub let default_max_frame_size : Int32 = 16384

///|
/// The protocol-defined maximum for `SETTINGS_MAX_FRAME_SIZE`: 2^24 - 1.
pub let max_frame_size_limit : Int32 = 16777215

///|
/// Decode the 9-byte frame header at the front of `data`.
pub fn decode_frame_header(data : BytesView) -> FrameHeader raise FrameError {
  guard data.length() >= 9 else { raise FrameError::Incomplete }
  let length = (data[0].to_int() << 16) |
    (data[1].to_int() << 8) |
    data[2].to_int()
  let kind = FrameType::of(data[3].to_int())
  let flags = data[4].to_int()
  // The stream identifier's reserved high bit must be ignored, not treated as
  // part of the id: RFC 9113 §4.1 requires it to be zero on send and ignored on
  // receive.
  let stream_raw = (data[5].to_int() << 24) |
    (data[6].to_int() << 16) |
    (data[7].to_int() << 8) |
    data[8].to_int()
  let stream_id = stream_raw & 0x7FFFFFFF
  { length, kind, flags, stream_id, }
}

///|
/// Encode a frame header followed by its payload.
pub fn encode_frame(
  out : @buffer.Buffer,
  kind : FrameType,
  flags : Int32,
  stream_id : Int32,
  payload : BytesView,
) -> Unit {
  let len = payload.length()
  out.write_byte(((len >> 16) & 0xFF).to_byte())
  out.write_byte(((len >> 8) & 0xFF).to_byte())
  out.write_byte((len & 0xFF).to_byte())
  out.write_byte(kind.code().to_byte())
  out.write_byte(flags.to_byte())
  let id = stream_id & 0x7FFFFFFF
  out.write_byte(((id >> 24) & 0xFF).to_byte())
  out.write_byte(((id >> 16) & 0xFF).to_byte())
  out.write_byte(((id >> 8) & 0xFF).to_byte())
  out.write_byte((id & 0xFF).to_byte())
  out.write_bytesview(payload)
}

///|
/// A complete frame: header plus body.
pub(all) struct Frame {
  header : FrameHeader
  payload : Bytes
}

///|
/// The outcome of pulling one frame off a buffer.
pub(all) enum Parsed {
  /// A complete frame and the number of bytes it consumed.
  Frame(Frame, Int32)
  /// More bytes are needed.
  Incomplete
}

///|
/// Parse one frame from `data`, rejecting a payload larger than `max_frame_size`.
pub fn parse_frame(
  data : BytesView,
  max_frame_size~ : Int32,
) -> Parsed raise FrameError {
  match decode_frame_header(data) {
    header => {
      guard header.length <= max_frame_size else {
        raise FrameError::TooLarge(header.length)
      }
      let total = 9 + header.length
      guard data.length() >= total else { return Parsed::Incomplete }
      Parsed::Frame({ header, payload: data[9:total].to_owned(), }, total)
    }
  }
}

///|
/// HTTP/2 framing errors.
#derive(Debug)
pub(all) suberror FrameError {
  /// Fewer than 9 bytes of frame header, or fewer than the declared payload.
  Incomplete
  /// A frame body exceeded the negotiated maximum.
  TooLarge(Int32)
  /// The frame body does not match its type's grammar.
  Malformed(String)
}

///|
/// One `SETTINGS` entry.
pub(all) struct Setting {
  id : Int32
  value : Int32
}

///|
pub fn setting_header_table_size() -> Int32 {
  0x1
}

///|
pub fn setting_enable_push() -> Int32 {
  0x2
}

///|
pub fn setting_max_concurrent_streams() -> Int32 {
  0x3
}

///|
pub fn setting_initial_window_size() -> Int32 {
  0x4
}

///|
pub fn setting_max_frame_size() -> Int32 {
  0x5
}

///|
pub fn setting_max_header_list_size() -> Int32 {
  0x6
}

///|
/// Decode a `SETTINGS` payload into entries.
pub fn decode_settings(payload : BytesView) -> Array[Setting] raise FrameError {
  guard payload.length() % 6 == 0 else {
    raise FrameError::Malformed("SETTINGS payload is not a multiple of 6")
  }
  let out = []
  let mut i = 0
  while i < payload.length() {
    let id = (payload[i].to_int() << 8) | payload[i + 1].to_int()
    let value = (payload[i + 2].to_int() << 24) |
      (payload[i + 3].to_int() << 16) |
      (payload[i + 4].to_int() << 8) |
      payload[i + 5].to_int()
    out.push({ id, value, })
    i = i + 6
  }
  out
}

///|
/// Encode `SETTINGS` entries into a payload.
pub fn encode_settings(settings : Array[Setting]) -> Bytes {
  let out = @buffer.Buffer()
  for s in settings {
    out.write_byte(((s.id >> 8) & 0xFF).to_byte())
    out.write_byte((s.id & 0xFF).to_byte())
    out.write_byte(((s.value >> 24) & 0xFF).to_byte())
    out.write_byte(((s.value >> 16) & 0xFF).to_byte())
    out.write_byte(((s.value >> 8) & 0xFF).to_byte())
    out.write_byte((s.value & 0xFF).to_byte())
  }
  out.to_bytes()
}

///|
/// Decode a `WINDOW_UPDATE` or `RST_STREAM` 4-byte payload.
pub fn decode_u32(payload : BytesView) -> Int32 raise FrameError {
  guard payload.length() == 4 else {
    raise FrameError::Malformed("expected a 4-byte payload")
  }
  (
    (payload[0].to_int() << 24) |
    (payload[1].to_int() << 16) |
    (payload[2].to_int() << 8) |
    payload[3].to_int()
  ) &
  0x7FFFFFFF
}

///|
/// The `GOAWAY` payload: last stream id and an error code, then debug data.
pub(all) struct Goaway {
  last_stream_id : Int32
  error_code : Int32
  debug : Bytes
}

///|
pub fn decode_goaway(payload : BytesView) -> Goaway raise FrameError {
  guard payload.length() >= 8 else {
    raise FrameError::Malformed("GOAWAY payload shorter than 8 bytes")
  }
  let last = (
      (payload[0].to_int() << 24) |
      (payload[1].to_int() << 16) |
      (payload[2].to_int() << 8) |
      payload[3].to_int()
    ) &
    0x7FFFFFFF
  let code = (payload[4].to_int() << 24) |
    (payload[5].to_int() << 16) |
    (payload[6].to_int() << 8) |
    payload[7].to_int()
  { last_stream_id: last, error_code: code, debug: payload[8:].to_owned(), }
}

///|
/// HTTP/2 error codes (RFC 9113 §7).
pub fn error_no_error() -> Int32 {
  0x0
}

///|
pub fn error_protocol() -> Int32 {
  0x1
}

///|
pub fn error_internal() -> Int32 {
  0x2
}

///|
pub fn error_flow_control() -> Int32 {
  0x3
}

///|
pub fn error_settings_timeout() -> Int32 {
  0x4
}

///|
pub fn error_stream_closed() -> Int32 {
  0x5
}

///|
pub fn error_frame_size() -> Int32 {
  0x6
}

///|
pub fn error_refused_stream() -> Int32 {
  0x7
}

///|
pub fn error_cancel() -> Int32 {
  0x8
}

///|
pub fn error_compression() -> Int32 {
  0x9
}

///|
/// The connection preface a client sends before its first frame (RFC 9113 §3.4).
pub fn client_preface() -> Bytes {
  b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
}

///|
test "frame header round trip" {
  let out = @buffer.Buffer()
  encode_frame(out, FrameType::Headers, flag_end_headers(), 5, b"abc")
  let bytes = out.to_bytes()
  let header = decode_frame_header(bytes) catch { _ => fail("header") }
  assert_eq(header.length, 3)
  assert_eq(header.kind, FrameType::Headers)
  assert_eq(header.flags, 4)
  assert_eq(header.stream_id, 5)
  let parsed = parse_frame(bytes, max_frame_size=16384) catch {
    _ => fail("parse")
  }
  match parsed {
    Parsed::Frame(frame, used) => {
      assert_eq(used, 12)
      assert_eq(frame.payload, b"abc")
    }
    Parsed::Incomplete => fail("incomplete")
  }
}

///|
test "reserved stream id bit is ignored" {
  // A peer that sets the reserved bit must still be understood.
  let bytes = b"\x00\x00\x00\x00\x05\x80\x00\x00\x01"
  let header = decode_frame_header(bytes) catch { _ => fail("header") }
  assert_eq(header.stream_id, 1)
}

///|
test "settings round trip" {
  let settings = [
    Setting::{ id: setting_max_concurrent_streams(), value: 100, },
    Setting::{ id: setting_initial_window_size(), value: 65535, },
  ]
  let payload = encode_settings(settings)
  let decoded = decode_settings(payload) catch { _ => fail("settings") }
  assert_eq(decoded.length(), 2)
  assert_eq(decoded[0].id, 3)
  assert_eq(decoded[0].value, 100)
  assert_eq(decoded[1].id, 4)
  assert_eq(decoded[1].value, 65535)
}

///|
test "a settings payload not divisible by six is malformed" {
  let r = try {
    ignore(decode_settings(b"\x00\x03\x00"))
    false
  } catch {
    FrameError::Malformed(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "an oversized frame is rejected before its body arrives" {
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Data,
    0,
    1,
    Bytes::from_array(FixedArray::make(20000, b'x')),
  )
  let r = try {
    ignore(parse_frame(out.to_bytes(), max_frame_size=16384))
    false
  } catch {
    FrameError::TooLarge(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "goaway round trip" {
  let payload = b"\x00\x00\x00\x07\x00\x00\x00\x00debug"
  let g = decode_goaway(payload) catch { _ => fail("goaway") }
  assert_eq(g.last_stream_id, 7)
  assert_eq(g.error_code, 0)
  assert_eq(@utf8.decode_lossy(g.debug), "debug")
}
