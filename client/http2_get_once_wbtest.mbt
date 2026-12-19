///|
fn h2_once_frame(
  kind : @http2.FrameType,
  flags : Int32,
  stream_id : Int32,
  payload : Bytes,
) -> Bytes {
  let out = @buffer.Buffer()
  @http2.encode_frame(out, kind, flags, stream_id, payload[:])
  out.to_bytes()
}

///|
fn h2_once_settings(entries : Array[@http2.Setting]) -> Bytes {
  h2_once_frame(
    @http2.FrameType::Settings,
    0,
    0,
    @http2.encode_settings(entries),
  )
}

///|
struct H2OnceReader {
  input : Bytes
  mut offset : Int32
}

///|
fn H2OnceReader::new(input : Bytes) -> H2OnceReader {
  { input, offset: 0, }
}

///|
fn H2OnceReader::read(self : H2OnceReader, limit : Int32) -> Bytes? {
  if self.offset >= self.input.length() {
    return None
  }
  let end = (self.offset + limit).min(self.input.length())
  let chunk = self.input[self.offset:end].to_owned()
  self.offset = end
  Some(chunk)
}

///|
async fn h2_once_get_outcome(url : Url, input : Bytes) -> Http2GetOnceError? {
  let reader = H2OnceReader::new(input)
  try {
    ignore(
      http2_get_once(
        url,
        write=_ => (),
        read=limit => reader.read(limit),
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    None
  } catch {
    error => Some(error)
  }
}

///|
async fn h2_once_post_outcome(url : Url, input : Bytes) -> Http2GetOnceError? {
  let reader = H2OnceReader::new(input)
  try {
    ignore(
      http2_post_once(
        url,
        b"{}",
        content_type="application/json",
        write=_ => (),
        read=limit => reader.read(limit),
        max_body_bytes=16,
        timeout_ms=1000,
      ),
    )
    None
  } catch {
    error => Some(error)
  }
}

///|
async test "one-shot HTTP/2 POST validates body size and content type" {
  let url = Url::parse("http://catalog.example/books")
  let mut writes = 0
  let too_large = try {
    ignore(
      http2_post_once(
        url,
        Bytes::make(16385, b'x'),
        content_type="text/plain",
        write=_ => writes += 1,
        read=_ => None,
        max_body_bytes=1024,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::BudgetExceeded => true
    _ => false
  }
  assert_true(too_large)
  for content_type in ["", " text/plain", "text/plain "] {
    let invalid = try {
      ignore(
        http2_post_once(
          url,
          b"{}",
          content_type~,
          write=_ => writes += 1,
          read=_ => None,
          max_body_bytes=1024,
          timeout_ms=1000,
        ),
      )
      false
    } catch {
      Http2GetOnceError::InvalidOptions => true
      _ => false
    }
    assert_true(invalid)
  }
  assert_eq(writes, 0)
}

///|
async test "one-shot HTTP/2 GET rejects invalid options and oversized targets" {
  let url = Url::parse("http://catalog.example/books")
  let mut calls = 0
  let write : async (Bytes) -> Unit = bytes => {
    ignore(bytes)
    calls += 1
  }
  let read : async (Int32) -> Bytes? = _limit => {
    calls += 1
    None
  }
  let cases : Array[(Int32, Int32)] = [(-1, 1000), (5, 0), (65536, 1000)]
  for (max_body_bytes, timeout_ms) in cases {
    let invalid = try {
      ignore(http2_get_once(url, write~, read~, max_body_bytes~, timeout_ms~))
      false
    } catch {
      Http2GetOnceError::InvalidOptions => true
      _ => false
    }
    assert_true(invalid)
  }
  let long_target = { ..url, path: "/" + "a".repeat(8200), }
  let oversized = try {
    ignore(
      http2_get_once(
        long_target,
        write~,
        read~,
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::BudgetExceeded => true
    _ => false
  }
  assert_true(oversized)
  assert_eq(calls, 0)
}

///|
async test "one-shot HTTP/2 GET reports EOF, empty reads, and oversized reads" {
  let url = Url::parse("http://catalog.example/books")
  let eof = try {
    ignore(
      http2_get_once(
        url,
        write=_ => (),
        read=_ => None,
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::UnexpectedEof => true
    _ => false
  }
  assert_true(eof)
  for chunk in [b"", b"1234567890"] {
    let invalid = try {
      ignore(
        http2_get_once(
          url,
          write=_ => (),
          read=_ => Some(chunk),
          max_body_bytes=5,
          timeout_ms=1000,
        ),
      )
      false
    } catch {
      Http2GetOnceError::InvalidReadSize => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
async test "one-shot HTTP/2 rejects malformed SETTINGS and oversized frames" {
  let url = Url::parse("http://catalog.example/books")
  let malformed_settings = h2_once_frame(
    @http2.FrameType::Settings,
    0,
    0,
    b"\x00\x01",
  )
  assert_true(
    h2_once_get_outcome(url, malformed_settings)
    is Some(Http2GetOnceError::Frame(_)),
  )
  let oversized_header = b"\x00\x40\x01\x00\x00\x00\x00\x00\x00"
  assert_true(
    h2_once_get_outcome(url, oversized_header)
    is Some(Http2GetOnceError::BudgetExceeded),
  )
  let zero_streams = h2_once_settings([
    @http2.Setting::{ id: @http2.setting_max_concurrent_streams(), value: 0, },
  ])
  assert_true(
    h2_once_get_outcome(url, zero_streams)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
  let tiny_headers = h2_once_settings([
    @http2.Setting::{ id: @http2.setting_max_header_list_size(), value: 0, },
  ])
  assert_true(
    h2_once_get_outcome(url, tiny_headers)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
}

///|
async test "one-shot HTTP/2 handles mid-stream SETTINGS and rejects bad control frames" {
  let url = Url::parse("http://catalog.example/books")
  let settings = @http2.server_settings_frame() +
    h2_once_settings([
      @http2.Setting::{
        id: @http2.setting_initial_window_size(),
        value: 70000,
      },
    ])
  let writes = []
  let reader = H2OnceReader::new(
    settings + @http2.encode_response(1, 200, [], b"ok", max_frame_size=16384),
  )
  let ok = http2_get_once(
    url,
    write=bytes => writes.push(bytes),
    read=limit => reader.read(limit),
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(ok.head.status, 200)
  assert_eq(ok.body, b"ok")
  let acks = writes
    .filter(bytes => bytes == @http2.settings_ack_frame())
    .length()
  assert_eq(acks, 2)
  let bad_ping = @http2.server_settings_frame() +
    h2_once_frame(@http2.FrameType::Ping, 0, 0, b"short")
  assert_true(
    h2_once_get_outcome(url, bad_ping)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
  let bad_ack = @http2.server_settings_frame() +
    h2_once_frame(@http2.FrameType::Settings, @http2.flag_ack(), 0, b"x")
  assert_true(
    h2_once_get_outcome(url, bad_ack)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
  let bad_push = @http2.server_settings_frame() +
    h2_once_settings([
      @http2.Setting::{ id: @http2.setting_enable_push(), value: 1, },
    ])
  assert_true(
    h2_once_get_outcome(url, bad_push) is Some(Http2GetOnceError::Protocol(_)),
  )
  let unknown = @http2.server_settings_frame() +
    h2_once_frame(@http2.FrameType::Priority, 0, 0, b"")
  assert_true(
    h2_once_get_outcome(url, unknown)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
  let bad_goaway = @http2.server_settings_frame() +
    h2_once_frame(@http2.FrameType::Goaway, 0, 0, b"\x00")
  assert_true(
    h2_once_get_outcome(url, bad_goaway) is Some(Http2GetOnceError::Frame(_)),
  )
}

///|
async test "one-shot HTTP/2 POST accepts flow-control updates and rejects invalid ones" {
  let url = Url::parse("http://catalog.example/books")
  let input = @http2.server_settings_frame() +
    h2_once_settings([
      @http2.Setting::{
        id: @http2.setting_initial_window_size(),
        value: 70000,
      },
    ]) +
    @http2.window_update_frame(0, 10) +
    @http2.window_update_frame(1, 10) +
    @http2.encode_response(1, 201, [], b"made", max_frame_size=16384)
  let writes = []
  let reader = H2OnceReader::new(input)
  let created = http2_post_once(
    url,
    b"{}",
    content_type="application/json",
    write=bytes => writes.push(bytes),
    read=limit => reader.read(limit),
    max_body_bytes=16,
    timeout_ms=1000,
  )
  assert_eq(created.response.head.status, 201)
  assert_eq(created.response.body, b"made")
  let settings = @http2.server_settings_frame()
  let short_update = settings +
    h2_once_frame(@http2.FrameType::WindowUpdate, 0, 0, b"\x00\x00\x01")
  assert_true(
    h2_once_post_outcome(url, short_update) is Some(Http2GetOnceError::Frame(_)),
  )
  let zero_update = settings +
    h2_once_frame(@http2.FrameType::WindowUpdate, 0, 0, b"\x00\x00\x00\x00")
  assert_true(
    h2_once_post_outcome(url, zero_update)
    is Some(Http2GetOnceError::UnsupportedPeer),
  )
  let connection_overflow = settings + @http2.window_update_frame(0, 2147483647)
  assert_true(
    h2_once_post_outcome(url, connection_overflow)
    is Some(Http2GetOnceError::Protocol(_)),
  )
  let stream_overflow = settings + @http2.window_update_frame(1, 2147483647)
  assert_true(
    h2_once_post_outcome(url, stream_overflow)
    is Some(Http2GetOnceError::Protocol(_)),
  )
}

///|
async test "one-shot HTTP/2 enforces body limits and wires the receive window" {
  let url = Url::parse("http://catalog.example/assets/catalog.txt")
  let hit = Ref(false)
  let wire = @http2.server_settings_frame() +
    @http2.encode_headers(1, 200, [], end_stream=false) +
    @http2.encode_data(1, b"books", end_stream=true)
  let reader = H2OnceReader::new(wire)
  let limited = try {
    ignore(
      http2_read_once(
        Get,
        url,
        write=_ => (),
        read=limit => reader.read(limit),
        max_body_bytes=2,
        timeout_ms=1000,
        receive_window=65535,
        decoded_limit_hit=hit,
        decode=h2_once_decode_buffered,
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(limited is Some(Http2GetOnceError::BudgetExceeded))
  assert_true(hit.val)
  // Padded DATA counts wire bytes against the receive window even when the
  // decoded body stays under the body cap.
  let padded = @buffer.Buffer()
  padded.write_byte(b'\xff')
  padded.write_bytesview(Bytes::make(300, b'x'))
  padded.write_bytesview(Bytes::make(255, b'\x00'))
  let padded_frame = h2_once_frame(
    @http2.FrameType::Data,
    @http2.flag_padded(),
    1,
    padded.to_bytes(),
  )
  let flow_wire = @http2.server_settings_frame() +
    @http2.encode_headers(1, 200, [], end_stream=false) +
    padded_frame +
    padded_frame
  let flow_reader = H2OnceReader::new(flow_wire)
  let flow_limited = try {
    ignore(
      http2_read_once(
        Get,
        url,
        write=_ => (),
        read=limit => flow_reader.read(limit),
        max_body_bytes=1000,
        timeout_ms=1000,
        receive_window=1000,
        decode=h2_once_decode_buffered,
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(flow_limited is Some(Http2GetOnceError::BudgetExceeded))
  // Opt-in credit replenishment reads a response larger than the window.
  let asset = Bytes::make(70000, b'x')
  let credit_wire = @http2.server_settings_frame() +
    @http2.encode_response(
      1,
      200,
      [@http2.Field::{ name: "content-length", value: "70000", }],
      asset,
      max_frame_size=16384,
    )
  let credit_writes = []
  let credit_reader = H2OnceReader::new(credit_wire)
  let large = http2_read_once(
    Get,
    url,
    write=bytes => credit_writes.push(bytes),
    read=limit => credit_reader.read(limit),
    max_body_bytes=70000,
    timeout_ms=1000,
    receive_window=65535,
    replenish_response_credit=true,
    decode=h2_once_decode_buffered,
  )
  assert_eq(large.head.status, 200)
  assert_eq(large.body.length(), 70000)
  assert_true(
    credit_writes.any(bytes => bytes == @http2.window_update_frame(0, 32768)),
  )
}

///|
async test "one-shot HTTP/2 sends optional request fields and reuses a sequential session" {
  let url = Url::parse("http://catalog.example/books")
  let first_wire = @http2.server_settings_frame() +
    @http2.encode_response(1, 200, [], b"one", max_frame_size=16384)
  let writes1 = []
  let reader1 = H2OnceReader::new(first_wire)
  let first = http2_read_once(
    Get,
    url,
    write=bytes => writes1.push(bytes),
    read=limit => reader1.read(limit),
    max_body_bytes=128,
    timeout_ms=1000,
    receive_window=65535,
    accept=Some("text/plain"),
    identity_encoding=true,
    stored_cookie="a=b",
    decode=h2_once_decode_buffered,
  )
  assert_eq(first.body, b"one")
  let server = @http2.Http2Conn::new()
  for bytes in writes1 {
    server.feed(bytes)
  }
  assert_true(server.next() is Some(@http2.Event::SettingsAck))
  guard server.next() is Some(@http2.Event::Headers(request)) else {
    fail("expected the one-shot request head")
  }
  assert_true(
    request.headers.any(field => {
      @util.eq_ignore_case(field.name, "accept") && field.value == "text/plain"
    }),
  )
  assert_true(
    request.headers.any(field => {
      @util.eq_ignore_case(field.name, "accept-encoding") &&
      field.value == "identity"
    }),
  )
  assert_true(
    request.headers.any(field => {
      @util.eq_ignore_case(field.name, "cookie") && field.value == "a=b"
    }),
  )
  let session = H2Sequential::new()
  let settings = @http2.server_settings_frame()
  let first_session_reader = H2OnceReader::new(
    settings + @http2.encode_response(1, 200, [], b"one", max_frame_size=16384),
  )
  let session_writes = []
  let first_session = http2_read_once(
    Get,
    url,
    write=bytes => session_writes.push(bytes),
    read=limit => first_session_reader.read(limit),
    max_body_bytes=128,
    timeout_ms=1000,
    receive_window=65535,
    session~,
    decode=h2_once_decode_buffered,
  )
  assert_eq(first_session.body, b"one")
  assert_eq(session.next_stream, 3)
  // Reused connection: stream 3 needs no new handshake or peer settings.
  let second_wire = @http2.encode_headers(3, 200, [], end_stream=false) +
    @http2.encode_data(3, b"two", end_stream=true)
  let second_reader = H2OnceReader::new(second_wire)
  let second_writes = []
  let second = http2_read_once(
    Get,
    url,
    write=bytes => second_writes.push(bytes),
    read=limit => second_reader.read(limit),
    max_body_bytes=128,
    timeout_ms=1000,
    receive_window=65535,
    session~,
    decode=(frames, verb, cap) => {
      @http2.Decoder::new().decode_client_buffered_response(
        frames,
        stream_id=3,
        verb~,
        max_frames=127,
        max_body_bytes=cap,
      )
    },
  )
  assert_eq(second.body, b"two")
  assert_eq(session.next_stream, 5)
  assert_true(
    second_writes.any(bytes => bytes == @http2.window_update_frame(0, 3)),
  )
  // The last legal stream id ends reuse.
  session.next_stream = 2147483647
  let last_wire = @http2.encode_headers(2147483647, 200, [], end_stream=false) +
    @http2.encode_data(2147483647, b"last", end_stream=true)
  let last_reader = H2OnceReader::new(last_wire)
  let last = http2_read_once(
    Get,
    url,
    write=_ => (),
    read=limit => last_reader.read(limit),
    max_body_bytes=128,
    timeout_ms=1000,
    receive_window=65535,
    session~,
    decode=(frames, verb, cap) => {
      @http2.Decoder::new().decode_client_buffered_response(
        frames,
        stream_id=2147483647,
        verb~,
        max_frames=127,
        max_body_bytes=cap,
      )
    },
  )
  assert_eq(last.body, b"last")
  assert_eq(session.next_stream, 0)
  assert_false(session.can_reuse())
}
