///|
/// Minimal in-memory transport for exercising the multiplex session state
/// machine without opening sockets or TLS handles.
struct MuxFuzzTransport {
  output : @buffer.Buffer
  mut closed : Bool
}

///|
impl @server.Transport for MuxFuzzTransport with fn peer_addr(self) {
  ignore(self.closed)
  None
}

///|
impl @server.Transport for MuxFuzzTransport with fn read_some(_self, max_len~) {
  ignore(max_len)
  None
}

///|
impl @server.Transport for MuxFuzzTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
impl @server.Transport for MuxFuzzTransport with fn close(self) {
  self.closed = true
}

///|
fn muxf_session() -> H2MuxSession {
  let lease : HttpsClientLease = {
    direct_tcp: None,
    raw: MuxFuzzTransport::{ output: @buffer.Buffer(), closed: false, },
    handle: 0L,
    read_wire: async fn(_limit) {
      @async.pause()
      None
    },
    protocol: H2,
    closed: false,
    h2_session: None,
    opened_at: 0L,
  }
  H2MuxSession::new(lease)
}

///|
fn muxf_raw_frame(
  kind : @http2.FrameType,
  flags : Int32,
  stream_id : Int32,
  payload : Bytes,
) -> @http2.Frame {
  @http2.Frame::{
    header: @http2.FrameHeader::{
      length: payload.length(),
      kind,
      flags,
      stream_id,
    },
    payload,
  }
}

///|
fn muxf_wire_frame(wire : Bytes) -> @http2.Frame raise {
  let parsed = @http2.parse_frame(wire[:], max_frame_size=1048576) catch {
    _ => fail("frame parse failed")
  }
  match parsed {
    @http2.Parsed::Frame(frame, _) => frame
    _ => fail("expected one complete frame")
  }
}

///|
fn muxf_stream(id : Int32, verb : @http.Method) -> H2MuxStream {
  {
    id,
    verb,
    max_body_bytes: 8,
    head: None,
    body: @buffer.Buffer(),
    body_len: 0,
    pull_response: false,
    delivery: None,
    complete: false,
    failure: None,
    send_window: 65535L,
    upload: b"",
    upload_offset: 0,
    upload_present: false,
    head_bytes: b"",
    head_sent: false,
    upload_stream: None,
    content_length: None,
    upload_done: false,
    upload_total: 0L,
    pending_chunk: b"",
    pending_offset: 0,
  }
}

///|
async fn muxf_error(session : H2MuxSession, frame : @http2.Frame) -> String {
  try {
    session.handle_frame(frame)
    "<none>"
  } catch {
    MuxIssue(MuxProtocol(message)) => message
    MuxIssue(_) => "<issue>"
    MuxFrame(_) => "<frame>"
  }
}

///|
async test "fuzz: mux rejects malformed SETTINGS, PING, and WINDOW_UPDATE frames" {
  let bad_push = muxf_raw_frame(
    @http2.FrameType::Settings,
    0,
    0,
    b"\x00\x02\x00\x00\x00\x01",
  )
  let bad_window_size = muxf_raw_frame(
    @http2.FrameType::Settings,
    0,
    0,
    b"\x00\x04\x80\x00\x00\x00",
  )
  let bad_frame_size = muxf_raw_frame(
    @http2.FrameType::Settings,
    0,
    0,
    b"\x00\x05\x00\x00\x00\x64",
  )
  let malformed_settings = muxf_raw_frame(
    @http2.FrameType::Settings,
    0,
    0,
    b"\x00\x01\x00",
  )
  for
    (frame, expected) in [
      (
        muxf_raw_frame(@http2.FrameType::Settings, 0, 1, b""),
        "SETTINGS on a stream",
      ),
      (
        muxf_raw_frame(
          @http2.FrameType::Settings,
          @http2.flag_ack(),
          0,
          b"\x00\x01\x00\x00\x00\x01",
        ),
        "nonempty SETTINGS ACK",
      ),
      (bad_push, "invalid peer settings"),
      (bad_window_size, "invalid peer settings"),
      (bad_frame_size, "invalid peer settings"),
      (malformed_settings, "<frame>"),
      (
        muxf_raw_frame(@http2.FrameType::Ping, 0, 1, b"12345678"),
        "invalid PING",
      ),
      (muxf_raw_frame(@http2.FrameType::Ping, 0, 0, b"1234"), "invalid PING"),
      (
        muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 0, b"\x00\x00\x00"),
        "<frame>",
      ),
      (
        muxf_raw_frame(
          @http2.FrameType::WindowUpdate,
          0,
          0,
          b"\x00\x00\x00\x00",
        ),
        "zero WINDOW_UPDATE",
      ),
      (
        muxf_raw_frame(@http2.FrameType::PushPromise, 0, 1, b""),
        "server push is disabled",
      ),
      (muxf_raw_frame(@http2.FrameType::Priority, 0, 1, b""), "<none>"),
      (
        muxf_raw_frame(@http2.FrameType::Unknown(99), 0, 0, b"payload"),
        "<none>",
      ),
    ] {
    let session = muxf_session()
    assert_eq(muxf_error(session, frame), expected)
    let closes_session = expected != "<none>" && expected != "<frame>"
    assert_eq(session.closed, closes_session)
  }
  // Connection and stream window overflow are bounded and explicit.
  let overflow_session = muxf_session()
  overflow_session.conn_send_window = 2147483647L
  assert_eq(
    muxf_error(
      overflow_session,
      muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 0, b"\x00\x00\x00\x01"),
    ),
    "connection send window overflow",
  )
  assert_true(overflow_session.closed)
  let stream_session = muxf_session()
  let stream = muxf_stream(3, @http.Get)
  stream.send_window = 2147483647L
  stream_session.streams[3] = stream
  stream_session.active_streams = 1
  assert_eq(
    muxf_error(
      stream_session,
      muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 3, b"\x00\x00\x00\x01"),
    ),
    "stream send window overflow",
  )
  assert_true(stream_session.closed)
  // Ordinary window updates adjust the bounded counters; unknown streams are
  // ignored without error.
  let update_session = muxf_session()
  let live = muxf_stream(1, @http.Get)
  update_session.streams[1] = live
  update_session.active_streams = 1
  update_session.handle_frame(
    muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 0, b"\x00\x00\x00\x05"),
  )
  update_session.handle_frame(
    muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 1, b"\x00\x00\x00\x07"),
  )
  update_session.handle_frame(
    muxf_raw_frame(@http2.FrameType::WindowUpdate, 0, 9, b"\x00\x00\x00\x09"),
  )
  assert_eq(update_session.conn_send_window, 65540L)
  match update_session.streams.get(1) {
    Some(updated) => assert_eq(updated.send_window, 65542L)
    None => fail("stream 1 disappeared")
  }
  assert_false(update_session.closed)
}

///|
async test "fuzz: mux GOAWAY and RST_STREAM handle boundaries without corruption" {
  let bad_goaway = muxf_raw_frame(
    @http2.FrameType::Goaway,
    0,
    0,
    b"\x00\x00\x00\x01",
  )
  assert_eq(muxf_error(muxf_session(), bad_goaway), "<frame>")
  let goaway_session = muxf_session()
  goaway_session.streams[1] = muxf_stream(1, @http.Get)
  goaway_session.streams[3] = muxf_stream(3, @http.Post)
  goaway_session.active_streams = 2
  goaway_session.handle_frame(muxf_wire_frame(@http2.goaway_frame(1, 0)))
  assert_false(goaway_session.usable())
  assert_eq(goaway_session.peer_goaway_code, Some(0))
  match (goaway_session.streams.get(1), goaway_session.streams.get(3)) {
    (Some(kept), Some(dropped)) => {
      assert_true(kept.failure is None)
      assert_true(dropped.failure is Some(H2MuxIssue::MuxGoaway(0)))
    }
    _ => fail("GOAWAY lost streams")
  }
  // A second GOAWAY with a smaller last stream id keeps earlier failures.
  goaway_session.handle_frame(muxf_wire_frame(@http2.goaway_frame(0, 1)))
  match goaway_session.streams.get(1) {
    Some(now_dropped) =>
      assert_true(now_dropped.failure is Some(H2MuxIssue::MuxGoaway(1)))
    None => fail("stream 1 disappeared")
  }
  let bad_rst = muxf_raw_frame(@http2.FrameType::RstStream, 0, 1, b"\x00\x00")
  assert_eq(muxf_error(muxf_session(), bad_rst), "<frame>")
  let rst_session = muxf_session()
  rst_session.streams[1] = muxf_stream(1, @http.Get)
  let already_failed = muxf_stream(3, @http.Get)
  already_failed.failure = Some(H2MuxIssue::MuxBodyTooLarge(8L))
  rst_session.streams[3] = already_failed
  rst_session.active_streams = 2
  rst_session.handle_frame(muxf_wire_frame(@http2.rst_stream_frame(1, 2)))
  rst_session.handle_frame(muxf_wire_frame(@http2.rst_stream_frame(3, 8)))
  rst_session.handle_frame(muxf_wire_frame(@http2.rst_stream_frame(7, 0)))
  match rst_session.streams.get(1) {
    Some(reset) => assert_true(reset.failure is Some(H2MuxIssue::MuxReset(2)))
    None => fail("stream 1 disappeared")
  }
  match rst_session.streams.get(3) {
    Some(kept) =>
      assert_true(kept.failure is Some(H2MuxIssue::MuxBodyTooLarge(8L)))
    None => fail("stream 3 disappeared")
  }
  assert_eq(rst_session.streams.length(), 2)
  assert_false(rst_session.closed)
}

///|
async test "fuzz: mux response header blocks reject padding, priority, size, and ordering errors" {
  let bad_pad = muxf_raw_frame(
    @http2.FrameType::Headers,
    @http2.flag_padded() | @http2.flag_end_headers(),
    1,
    b"",
  )
  let overflow_pad = muxf_raw_frame(
    @http2.FrameType::Headers,
    @http2.flag_padded() | @http2.flag_end_headers(),
    1,
    b"\x05\x80",
  )
  let short_priority = muxf_raw_frame(
    @http2.FrameType::Headers,
    @http2.flag_priority() | @http2.flag_end_headers(),
    1,
    b"ab",
  )
  for
    (frame, expected) in [
      (
        muxf_raw_frame(
          @http2.FrameType::Headers,
          @http2.flag_end_headers(),
          0,
          b"",
        ),
        "response HEADERS on an invalid stream",
      ),
      (
        muxf_raw_frame(
          @http2.FrameType::Headers,
          @http2.flag_end_headers(),
          2,
          b"",
        ),
        "response HEADERS on an invalid stream",
      ),
      (
        muxf_raw_frame(
          @http2.FrameType::Continuation,
          @http2.flag_end_headers(),
          1,
          b"",
        ),
        "unexpected CONTINUATION",
      ),
      (bad_pad, "invalid response HEADERS payload"),
      (overflow_pad, "invalid response HEADERS payload"),
      (short_priority, "invalid response HEADERS payload"),
      (
        muxf_raw_frame(
          @http2.FrameType::Headers,
          @http2.flag_end_headers(),
          1,
          b"\xff",
        ),
        "invalid response HPACK block",
      ),
    ] {
    let session = muxf_session()
    assert_eq(muxf_error(session, frame), expected)
    assert_true(session.closed)
  }
  // Interleaved HEADERS and wrong-stream CONTINUATION are protocol failures.
  let interleaved = muxf_session()
  interleaved.handle_frame(
    muxf_raw_frame(@http2.FrameType::Headers, 0, 1, b"\x82"),
  )
  assert_eq(
    muxf_error(
      interleaved,
      muxf_raw_frame(
        @http2.FrameType::Headers,
        @http2.flag_end_headers(),
        3,
        b"\x82",
      ),
    ),
    "interleaved header block",
  )
  let wrong_stream = muxf_session()
  wrong_stream.handle_frame(
    muxf_raw_frame(@http2.FrameType::Headers, 0, 1, b"\x82"),
  )
  assert_eq(
    muxf_error(
      wrong_stream,
      muxf_raw_frame(
        @http2.FrameType::Continuation,
        @http2.flag_end_headers(),
        3,
        b"",
      ),
    ),
    "unexpected CONTINUATION",
  )
  // Exceeding the CONTINUATION frame budget and the assembled block budget.
  let too_many = muxf_session()
  let placeholder = muxf_raw_frame(@http2.FrameType::Headers, 0, 1, b"\x82")
  too_many.pending_head_frames = Some(Array::make(4096, placeholder))
  too_many.pending_head_id = 1
  assert_eq(
    muxf_error(
      too_many,
      muxf_raw_frame(
        @http2.FrameType::Continuation,
        @http2.flag_end_headers(),
        1,
        b"",
      ),
    ),
    "too many CONTINUATION frames",
  )
  let huge = muxf_session()
  let chunk = Bytes::make(16384, b'\x00')
  huge.handle_frame(muxf_raw_frame(@http2.FrameType::Headers, 0, 1, chunk))
  for i in 0..<4 {
    let flags = if i == 3 { @http2.flag_end_headers() } else { 0 }
    ignore(
      muxf_error(
        huge,
        muxf_raw_frame(@http2.FrameType::Continuation, flags, 1, chunk),
      ),
    )
  }
  assert_true(huge.closed)
}

///|
async test "fuzz: mux response fields and DATA validate order, status, trailers, and framing" {
  let encode_head = fn(status : String, extra : Array[@http2.Field]) {
    let fields = [@http2.Field::{ name: ":status", value: status, }]
    for field in extra {
      fields.push(field)
    }
    @http2.encode_fields(fields)
  }
  // Invalid and informational-ended response heads.
  for
    (status, extra, flags, expected) in [
      ("abc", [], @http2.flag_end_headers(), "invalid response head"),
      (
        "103",
        [],
        @http2.flag_end_headers() | @http2.flag_end_stream(),
        "informational response ended stream",
      ),
    ] {
    let session = muxf_session()
    session.streams[1] = muxf_stream(1, @http.Get)
    session.active_streams = 1
    let frame = muxf_raw_frame(
      @http2.FrameType::Headers,
      flags,
      1,
      encode_head(status, extra),
    )
    assert_eq(muxf_error(session, frame), expected)
  }
  // Valid response head sets state; a declared length mismatch fails the stream.
  let length_session = muxf_session()
  length_session.streams[1] = muxf_stream(1, @http.Get)
  length_session.active_streams = 1
  length_session.handle_frame(
    muxf_raw_frame(
      @http2.FrameType::Headers,
      @http2.flag_end_headers() | @http2.flag_end_stream(),
      1,
      encode_head("200", [@http2.Field::{ name: "content-length", value: "5", }]),
    ),
  )
  match length_session.streams.get(1) {
    Some(stream) => {
      assert_true(stream.complete)
      assert_true(stream.head is Some(_))
      match stream.failure {
        Some(H2MuxIssue::MuxProtocol(message)) =>
          assert_eq(message, "response length mismatch")
        _ => fail("expected response length mismatch failure")
      }
    }
    None => fail("stream 1 disappeared")
  }
  // Trailers require END_STREAM and lowercase valid field names.
  let trailer_session = muxf_session()
  trailer_session.streams[1] = muxf_stream(1, @http.Get)
  trailer_session.active_streams = 1
  trailer_session.handle_frame(
    muxf_raw_frame(
      @http2.FrameType::Headers,
      @http2.flag_end_headers(),
      1,
      encode_head("200", []),
    ),
  )
  let bad_trailer = muxf_raw_frame(
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    @http2.encode_fields([@http2.Field::{ name: "X-Bad", value: "value", }]),
  )
  assert_eq(
    muxf_error(trailer_session, bad_trailer),
    "invalid response trailer",
  )
  let no_end = muxf_session()
  no_end.streams[1] = muxf_stream(1, @http.Get)
  no_end.active_streams = 1
  no_end.handle_frame(
    muxf_raw_frame(
      @http2.FrameType::Headers,
      @http2.flag_end_headers(),
      1,
      encode_head("200", []),
    ),
  )
  assert_eq(
    muxf_error(
      no_end,
      muxf_raw_frame(
        @http2.FrameType::Headers,
        @http2.flag_end_headers(),
        1,
        @http2.encode_fields([
          @http2.Field::{ name: "location", value: "/next", },
        ]),
      ),
    ),
    "trailers without END_STREAM",
  )
  let good_trailer = muxf_session()
  good_trailer.streams[1] = muxf_stream(1, @http.Get)
  good_trailer.active_streams = 1
  good_trailer.handle_frame(
    muxf_raw_frame(
      @http2.FrameType::Headers,
      @http2.flag_end_headers(),
      1,
      encode_head("200", []),
    ),
  )
  good_trailer.handle_frame(
    muxf_raw_frame(
      @http2.FrameType::Headers,
      @http2.flag_end_headers() | @http2.flag_end_stream(),
      1,
      @http2.encode_fields([@http2.Field::{ name: "x-trailer", value: "done", }]),
    ),
  )
  match good_trailer.streams.get(1) {
    Some(stream) => assert_true(stream.complete)
    None => fail("stream 1 disappeared")
  }
  // DATA before a response head and malformed DATA frame identities fail closed.
  let data_session = muxf_session()
  data_session.streams[1] = muxf_stream(1, @http.Get)
  data_session.active_streams = 1
  assert_eq(
    muxf_error(data_session, muxf_raw_frame(@http2.FrameType::Data, 0, 1, b"")),
    "DATA before response head",
  )
  let malformed_data = muxf_session()
  assert_eq(
    muxf_error(
      malformed_data,
      muxf_raw_frame(@http2.FrameType::Data, 0, 2, b""),
    ),
    "<frame>",
  )
  // An empty DATA frame on an unknown stream is ignored without sending credit.
  let idle_session = muxf_session()
  idle_session.handle_frame(muxf_raw_frame(@http2.FrameType::Data, 0, 5, b""))
  assert_false(idle_session.closed)
}

///|
test "fuzz: removing a multiplex pool entry aborts and clears the session" {
  let key = "https://example.test|system"
  let client = Client::new()
  let session = muxf_session()
  client.h2_mux[key] = { opened_at: 10L, session, }
  client.remove_mux_session(key)
  assert_eq(client.h2_mux.length(), 0)
  assert_true(session.closed)
  client.remove_mux_session(key)
  assert_eq(client.h2_mux.length(), 0)
}
