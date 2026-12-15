///|
async test "h2 consumes request trailers separately and serves the next stream" {
  let app = @web.App::new()
    .try_post("/save", req => {
      let head = req.header("x-parts").unwrap_or("none")
      @web.Response::text(head + ":" + @utf8.decode_lossy(req.body()))
    })
    .try_get("/next", _ => @web.Response::text("next"))
  let wire = @buffer.Buffer()
  wire.write_bytesview(@http2.client_preface())
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers(),
    1,
    @http2.encode_fields(h2_post_head("/save", 5)),
  )
  wire.write_bytesview(@http2.encode_data(1, b"hello", end_stream=false))
  let block = @http2.encode_fields([{ name: "x-parts", value: "1", }])
  @http2.encode_frame(wire, Headers, @http2.flag_end_stream(), 1, block[:1])
  @http2.encode_frame(
    wire,
    Continuation,
    @http2.flag_end_headers(),
    1,
    block[1:],
  )
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    3,
    @http2.encode_fields([
      { name: ":method", value: "GET", },
      { name: ":scheme", value: "http", },
      { name: ":authority", value: "a", },
      { name: ":path", value: "/next", },
    ]),
  )
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_h2(app, transport)
  let result = transport.written()
  assert_eq(h2_response_status(result, 1), Some("200"))
  assert_eq(h2_response_status(result, 3), Some("200"))
  let body = data_body_of(result)
  assert_true(body.contains("none:hello"), msg=body)
  assert_true(body.contains("next"), msg=body)
}
