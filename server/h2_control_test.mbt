///|
/// SETTINGS are connection-wide even while a request is being received.
async test "h2 acknowledges each SETTINGS and padding-only DATA during an upload" {
  let app = @web.App::new().try_post("/save", req => {
    @web.Response::bytes(req.body())
  })
  let wire = @buffer.Buffer()
  wire.write_bytesview(@http2.client_preface())
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers(),
    1,
    @http2.encode_fields(h2_post_head("/save", 2)),
  )
  @http2.encode_frame(wire, Data, @http2.flag_padded(), 1, b"\x02hi\x00\x00")
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  @http2.encode_frame(wire, Ping, 0, 0, b"12345678")
  @http2.encode_frame(
    wire,
    Data,
    @http2.flag_padded() | @http2.flag_end_stream(),
    1,
    b"\x01\x00",
  )
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_h2(app, transport)
  let responses = @buffer.Buffer()
  for frame in h2_written_frames(transport.written()) {
    if frame.header.kind is WindowUpdate ||
      (
        (frame.header.kind is Settings || frame.header.kind is Ping) &&
        frame.header.flags == @http2.flag_ack()
      ) {
      @http2.encode_frame(
        responses,
        frame.header.kind,
        frame.header.flags,
        frame.header.stream_id,
        frame.payload,
      )
    }
  }
  let ack = @http2.settings_ack_frame()
  assert_eq(
    responses.to_bytes(),
    ack +
    ack +
    @http2.window_update_frame(0, 5) +
    @http2.window_update_frame(1, 5) +
    ack +
    @http2.ping_ack_frame(b"12345678") +
    @http2.window_update_frame(0, 2) +
    @http2.window_update_frame(1, 2),
  )
  assert_eq(data_body_of(transport.written()), "hi")
}

///|
/// The reader can parse WINDOW_UPDATE while both writers are blocked.
async test "h2 response tasks resume independently from zero stream credit" {
  let app = @web.App::new()
    .try_post("/fixed", _ => @web.Response::bytes(b"first"))
    .try_post("/live", _ => {
      @web.Response::stream(async fn(sink) {
        @web.BodySink::write(sink, b"third")
      })
    })
  let wire = h2_upload_prelude()
  @http2.encode_frame(
    wire,
    Settings,
    0,
    0,
    @http2.encode_settings([
      @http2.Setting::{ id: @http2.setting_initial_window_size(), value: 0, },
    ]),
  )
  for (id, path) in [(1, "/fixed"), (3, "/live")] {
    @http2.encode_frame(
      wire,
      Headers,
      @http2.flag_end_headers() | @http2.flag_end_stream(),
      id,
      @http2.encode_fields(h2_post_head(path, 0)),
    )
  }
  let gate = UploadGate::new(
    wire.to_bytes(),
    @http2.window_update_frame(3, 5) + @http2.window_update_frame(1, 5),
    fn(output) {
      h2_response_status(output, 1) == Some("200") &&
      h2_response_status(output, 3) == Some("200") &&
      h2_upload_body(output, 1) == b"" &&
      h2_upload_body(output, 3) == b""
    },
  )
  @async.with_timeout(2000, async fn() { serve_h2(app, gate) })
  assert_true(gate.observed)
  let output = gate.output.to_bytes()
  assert_eq(h2_upload_body(output, 1), b"first")
  assert_eq(h2_upload_body(output, 3), b"third")
}
