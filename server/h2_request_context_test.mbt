///|
async test "h2 joins split Cookie fields in wire order for the application" {
  let app = @web.App::new().try_get("/preferences", req => {
    let fields = req.inner().headers()
    let cookie = fields.get_all("cookie").join("|")
    let choice = req.cookie("theme").unwrap_or("none")
    let tags = fields.get_all("x-tag").join(",")
    @web.Response::text(cookie + ":" + choice + ":" + tags)
  })
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  let block = @http2.encode_fields([
    { name: ":method", value: "GET", },
    { name: ":scheme", value: "http", },
    { name: ":authority", value: "example.org", },
    { name: ":path", value: "/preferences", },
    { name: "cookie", value: "lang=en; units=metric", },
    { name: "x-tag", value: "a", },
    { name: "cookie", value: "theme=light", },
    { name: "cookie", value: "layout=wide", },
    { name: "x-tag", value: "b", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_stream() | @http2.flag_end_headers(),
    1,
    block,
  )
  let transport = ScriptedTransport::new(out.to_bytes())
  serve_h2(app, transport)
  assert_eq(
    data_body_of(transport.written()),
    "lang=en; units=metric; theme=light; layout=wide:light:a,b",
  )
}

///|
async test "h2 guards run once and preserve the peer and extensions through dispatch" {
  let calls = @ref.Ref(0)
  let count : &@web.Guard = CountingGuard::{ calls, }
  let context : &@web.Guard = ContextGuard::{ }
  let handler : @web.Handler = req => {
    let checked = req.extensions().get("checked").unwrap_or("no guard")
    let body = match req.body_stream() {
      Some(payload) => payload.read_all(limit=100L)
      None => req.body()
    }
    @web.Response::text(
      req.peer_addr().unwrap_or("missing") +
      checked +
      ":" +
      @utf8.decode_lossy(body),
    )
  }
  let app = @web.App::new()
    .try_post("/buffered", handler, guards=[count, context])
    .try_post("/stream", handler, guards=[count, context], streaming=true)
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  for (id, path) in [(1, "/buffered"), (3, "/stream")] {
    @http2.encode_frame(
      out,
      @http2.FrameType::Headers,
      @http2.flag_end_headers(),
      id,
      @http2.encode_fields(h2_post_head(path, 3)),
    )
    out.write_bytesview(@http2.encode_data(id, b"abc", end_stream=true))
  }
  let transport = ScriptedTransport::new(out.to_bytes())
  serve_h2(app, AddressedTransport(transport))
  let body = data_body_of(transport.written())
  assert_true(body.contains("192.0.2.1:4010/buffered:abc"), msg=body)
  assert_true(body.contains("192.0.2.1:4010/stream:abc"), msg=body)
  assert_eq(calls.val, 2)
}

///|
async test "h2 OPTIONS * uses the same server-wide service as HTTP/1.1" {
  let app = @web.App::new().try_route(@http.Options, "/", _ => {
    @web.Response::text("root")
  })
  let transport = ScriptedTransport::new(h2_request_frames("OPTIONS", "*"))
  serve_h2(app, transport)
  assert_eq(h2_response_status(transport.written(), 1), Some("204"))
  assert_eq(data_bytes_of(transport.written()), 0)
}
