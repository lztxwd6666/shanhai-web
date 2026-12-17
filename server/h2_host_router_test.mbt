///|
async test "h2 host routing keeps per-stream route caps and dispatch" {
  let mut short_calls = 0
  let short = @web.App::new().try_post(
    "/reports",
    _ => {
      short_calls += 1
      @web.Response::text("short")
    },
    body_limit=2L,
  )
  let large = @web.App::new().try_post(
    "/reports",
    req => @web.Response::text("files:" + @utf8.decode_lossy(req.body())),
    body_limit=8L,
  )
  let fallback = @web.App::new().try_post("/reports", _ => {
    @web.Response::text("default")
  })
  let hosts = @web.HostRouter::new(fallback)
    .with_host("reports.example", short)
    .with_host("files.example", large)
  let wire = h2_upload_prelude()
  for
    (id, authority) in [
      (1, "Reports.Example:8080"),
      (3, "files.example"),
      (5, "other.example"),
    ] {
    let head = @http2.encode_fields([
      { name: ":method", value: "POST", },
      { name: ":scheme", value: "http", },
      { name: ":authority", value: authority, },
      { name: ":path", value: "/reports", },
      { name: "content-length", value: "4", },
    ])
    @http2.encode_frame(
      wire,
      @http2.FrameType::Headers,
      @http2.flag_end_headers(),
      id,
      head,
    )
  }
  for id in [3, 1, 5] {
    wire.write_bytesview(@http2.encode_data(id, b"done", end_stream=true))
  }
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_host_h2(hosts, transport)
  let response = transport.written()
  assert_eq(h2_response_status(response, 1), Some("413"))
  assert_eq(h2_response_status(response, 3), Some("200"))
  assert_eq(h2_upload_body(response, 3), b"files:done")
  assert_eq(h2_response_status(response, 5), Some("200"))
  assert_eq(h2_upload_body(response, 5), b"default")
  assert_eq(short_calls, 0)
}

///|
async test "h2 routes https authorities independently on a caller-owned transport" {
  let catalog = @web.App::new().try_get("/catalog/{section}", req => {
    @web.Response::text("catalog:" + req.param("section").unwrap_or(""))
  })
  let fallback = @web.App::new().try_get("/catalog/{section}", _ => {
    @web.Response::text("default")
  })
  let hosts = @web.HostRouter::new(fallback).with_host(
    "catalog.example", catalog,
  )
  let wire = h2_upload_prelude()
  for (id, authority) in [(1, "Catalog.Example:443"), (3, "other.example")] {
    let head = @http2.encode_fields([
      { name: ":method", value: "GET", },
      { name: ":scheme", value: "https", },
      { name: ":authority", value: authority, },
      { name: ":path", value: "/catalog/new%20books", },
    ])
    @http2.encode_frame(
      wire,
      @http2.FrameType::Headers,
      @http2.flag_end_headers() | @http2.flag_end_stream(),
      id,
      head,
    )
  }
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_host_h2(hosts, transport)
  let response = transport.written()
  assert_eq(h2_response_status(response, 1), Some("200"))
  assert_eq(h2_upload_body(response, 1), b"catalog:new books")
  assert_eq(h2_response_status(response, 3), Some("200"))
  assert_eq(h2_upload_body(response, 3), b"default")
}
