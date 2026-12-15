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
