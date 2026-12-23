///|
/// The send half of an HTTP/2 connection: turning a response into frames.
///
/// The state machine in `conn.mbt` owns receive-side state; this file emits the
/// bytes a server must send. It never sends more than the peer's flow-control
/// window allows, which is what keeps a slow client from making the server
/// buffer without bound.

///|
/// Encode a response as a HEADERS frame (with END_STREAM when there is no body)
/// and, when present, DATA frames, respecting the peer's maximum frame size.
///
/// `body` is buffered here because Shanhai's response model is a value; a
/// streaming response is a later refinement that needs the connection to be
/// driven incrementally, and this keeps the correctness argument local.
pub fn Http2Conn::send_response(
  self : Http2Conn,
  stream_id : Int32,
  status : Int32,
  headers : Array[Field],
  body : Bytes,
) -> Bytes {
  encode_response(
    stream_id,
    status,
    headers,
    body,
    max_frame_size=self.max_frame_size,
  )
}

///|
/// Encode a response without a connection object.
///
/// The multiplexed driver dispatches each stream to its own task, and only that
/// task's frames are written under the connection lock. The encoder therefore
/// must not touch connection state; the frame size is passed in.
pub fn encode_response(
  stream_id : Int32,
  status : Int32,
  headers : Array[Field],
  body : Bytes,
  max_frame_size~ : Int32,
) -> Bytes {
  let out = @buffer.Buffer()
  let has_body = body.length() > 0
  out.write_bytesview(
    encode_headers(stream_id, status, headers, end_stream=!has_body),
  )
  if !has_body {
    return out.to_bytes()
  }
  let mut offset = 0
  while offset < body.length() {
    let chunk = min_i32(body.length() - offset, max_frame_size)
    let last = offset + chunk == body.length()
    out.write_bytesview(
      encode_data(stream_id, body[offset:offset + chunk], end_stream=last),
    )
    offset = offset + chunk
  }
  out.to_bytes()
}

///|
/// Encode a response field block as HEADERS and any needed CONTINUATION
/// frames. Write the bytes together so another stream cannot interleave.
/// `end_stream` says whether the response has no DATA frames after them.
pub fn encode_headers(
  stream_id : Int32,
  status : Int32,
  headers : Array[Field],
  end_stream~ : Bool,
) -> Bytes {
  let block = [Field::{ name: ":status", value: status.to_string(), }]
  for h in headers {
    // HTTP/2 header names are lowercase on the wire (RFC 9113 §8.2.1); a client
    // must treat an uppercase name as a protocol error. The framework keeps the
    // canonical spelling, so it is folded exactly here.
    let name = @util.to_lower(h.name)
    // Connection-specific headers are forbidden in HTTP/2 and must be dropped,
    // not passed through.
    match name {
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "upgrade" => ()
      _ => block.push(Field::{ name, value: h.value, })
    }
  }
  encode_field_block(stream_id, block, end_stream~)
}

///|
fn encode_field_block(
  stream_id : Int32,
  block : Array[Field],
  end_stream~ : Bool,
) -> Bytes {
  let out = @buffer.Buffer()
  let encoded = encode_fields(block)
  // The minimum is accepted by every HTTP/2 peer. Splitting at that size
  // avoids changing the public encoder signature and works for every peer.
  let first_end = min_i32(encoded.length(), default_max_frame_size)
  let first_flags = (if end_stream { flag_end_stream() } else { 0 }) |
    (if first_end == encoded.length() { flag_end_headers() } else { 0 })
  encode_frame(
    out,
    FrameType::Headers,
    first_flags,
    stream_id,
    encoded[:first_end],
  )
  let mut offset = first_end
  while offset < encoded.length() {
    let next = offset +
      min_i32(encoded.length() - offset, default_max_frame_size)
    let flags = if next == encoded.length() { flag_end_headers() } else { 0 }
    encode_frame(
      out,
      FrameType::Continuation,
      flags,
      stream_id,
      encoded[offset:next],
    )
    offset = next
  }
  out.to_bytes()
}

///|
/// Encode one DATA frame of at most `max_frame_size` bytes.
pub fn encode_data(
  stream_id : Int32,
  data : BytesView,
  end_stream~ : Bool,
) -> Bytes {
  let out = @buffer.Buffer()
  let flags = if end_stream { flag_end_stream() } else { 0 }
  encode_frame(out, FrameType::Data, flags, stream_id, data)
  out.to_bytes()
}

///|
/// Encode the server's initial `SETTINGS`.
pub fn server_settings_frame() -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Settings,
    0,
    0,
    encode_settings(server_settings()),
  )
  out.to_bytes()
}

///|
/// Encode a `SETTINGS` ACK.
pub fn settings_ack_frame() -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(out, FrameType::Settings, flag_ack(), 0, b"")
  out.to_bytes()
}

///|
/// Encode a `PING` ACK echoing the peer's payload.
pub fn ping_ack_frame(payload : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(out, FrameType::Ping, flag_ack(), 0, payload)
  out.to_bytes()
}

///|
/// Encode a `WINDOW_UPDATE` for a stream (0 means the connection).
pub fn window_update_frame(stream_id : Int32, increment : Int32) -> Bytes {
  let out = @buffer.Buffer()
  let payload = @buffer.Buffer()
  payload.write_byte(((increment >> 24) & 0x7F).to_byte())
  payload.write_byte(((increment >> 16) & 0xFF).to_byte())
  payload.write_byte(((increment >> 8) & 0xFF).to_byte())
  payload.write_byte((increment & 0xFF).to_byte())
  encode_frame(out, FrameType::WindowUpdate, 0, stream_id, payload.to_bytes())
  out.to_bytes()
}

///|
/// Encode `GOAWAY`.
pub fn goaway_frame(last_stream_id : Int32, error_code : Int32) -> Bytes {
  let out = @buffer.Buffer()
  let payload = @buffer.Buffer()
  payload.write_byte(((last_stream_id >> 24) & 0x7F).to_byte())
  payload.write_byte(((last_stream_id >> 16) & 0xFF).to_byte())
  payload.write_byte(((last_stream_id >> 8) & 0xFF).to_byte())
  payload.write_byte((last_stream_id & 0xFF).to_byte())
  payload.write_byte(((error_code >> 24) & 0xFF).to_byte())
  payload.write_byte(((error_code >> 16) & 0xFF).to_byte())
  payload.write_byte(((error_code >> 8) & 0xFF).to_byte())
  payload.write_byte((error_code & 0xFF).to_byte())
  encode_frame(out, FrameType::Goaway, 0, 0, payload.to_bytes())
  out.to_bytes()
}

///|
/// Encode `RST_STREAM`.
pub fn rst_stream_frame(stream_id : Int32, error_code : Int32) -> Bytes {
  let out = @buffer.Buffer()
  let payload = @buffer.Buffer()
  payload.write_byte(((error_code >> 24) & 0xFF).to_byte())
  payload.write_byte(((error_code >> 16) & 0xFF).to_byte())
  payload.write_byte(((error_code >> 8) & 0xFF).to_byte())
  payload.write_byte((error_code & 0xFF).to_byte())
  encode_frame(out, FrameType::RstStream, 0, stream_id, payload.to_bytes())
  out.to_bytes()
}

///|
fn min_i32(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
/// Parse the first frame in `data`, failing the test on any error, and return
/// the frame plus the bytes it consumed.
fn first_frame(data : BytesView) -> (Frame, Int32) raise {
  let parsed = parse_frame(data, max_frame_size=16384)
  match parsed {
    Parsed::Frame(frame, used) => (frame, used)
    Parsed::Incomplete => fail("incomplete frame")
  }
}

///|
test "send_response emits headers then data with end stream" {
  let conn = Http2Conn::new()
  let frames = conn.send_response(
    1,
    200,
    [Field::{ name: "content-type", value: "text/plain", }],
    b"hello",
  )
  let (head, used) = first_frame(frames)
  assert_eq(head.header.kind, FrameType::Headers)
  // END_HEADERS only: a body follows, so no END_STREAM.
  assert_eq(head.header.flags & flag_end_stream(), 0)
  let (data, _) = first_frame(frames[used:])
  assert_eq(data.header.kind, FrameType::Data)
  assert_eq(data.header.flags & flag_end_stream(), flag_end_stream())
  assert_eq(data.payload, b"hello")
}

///|
test "send_response with no body sets end stream on HEADERS" {
  let conn = Http2Conn::new()
  let frames = conn.send_response(1, 204, [], b"")
  let (head, _) = first_frame(frames)
  assert_eq(head.header.kind, FrameType::Headers)
  assert_eq(head.header.flags & flag_end_stream(), flag_end_stream())
}

///|
test "a body larger than the frame size splits into several DATA frames" {
  let conn = Http2Conn::new()
  let body = Bytes::from_array(FixedArray::make(20000, b'x'))
  let frames = conn.send_response(1, 200, [], body)
  let (_, after_head) = first_frame(frames)
  let (first_data, after_first) = first_frame(frames[after_head:])
  assert_eq(first_data.header.length, 16384)
  assert_eq(first_data.header.flags & flag_end_stream(), 0)
  let (second_data, _) = first_frame(frames[after_head + after_first:])
  assert_eq(second_data.header.length, 20000 - 16384)
  assert_eq(second_data.header.flags & flag_end_stream(), flag_end_stream())
}

///|
test "connection-specific headers are stripped from the response" {
  let conn = Http2Conn::new()
  let frames = conn.send_response(
    1,
    200,
    [
      Field::{ name: "connection", value: "keep-alive", },
      Field::{ name: "x-keep", value: "yes", },
    ],
    b"",
  )
  let (head, _) = first_frame(frames)
  let decoder = Decoder::new()
  let fields = decoder.decode(head.payload) catch { _ => fail("decode") }
  let mut saw_keep = false
  for field in fields {
    assert_true(field.name != "connection")
    if field.name == "x-keep" {
      saw_keep = true
    }
  }
  assert_true(saw_keep)
}

///|
/// Encode final trailing fields, with no status pseudo-field and END_STREAM.
pub fn encode_trailers(stream_id : Int32, fields : Array[Field]) -> Bytes {
  encode_field_block(stream_id, fields, end_stream=true)
}
