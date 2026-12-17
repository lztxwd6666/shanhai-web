///|
async test "plaintext host listener dispatch selects per-request apps after protocol sniffing" {
  let selected = @web.App::new().try_get("/catalog", _ => {
    @web.Response::text("books-catalog")
  })
  let fallback = @web.App::new().try_get("/catalog", _ => {
    @web.Response::text("default-catalog")
  })
  let router = @web.HostRouter::new(fallback).with_host(
    "books.example", selected,
  )
  let select = req => router.app_for(req)
  let h1 = ScriptedTransport::new(
    b"GET /catalog HTTP/1.1\r\nHost: books.example\r\n\r\nGET /catalog HTTP/1.1\r\nHost: other.example\r\n\r\n",
  )
  serve_plain_transport(select, h1, Config::new())
  let h1_response = @utf8.decode_lossy(h1.written())
  assert_true(h1_response.contains("books-catalog"))
  assert_true(h1_response.contains("default-catalog"))

  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  for (id, authority) in [(1, "books.example"), (3, "other.example")] {
    let fields = @http2.encode_fields([
      { name: ":method", value: "GET", },
      { name: ":scheme", value: "http", },
      { name: ":authority", value: authority, },
      { name: ":path", value: "/catalog", },
    ])
    @http2.encode_frame(
      out,
      @http2.FrameType::Headers,
      @http2.flag_end_stream() | @http2.flag_end_headers(),
      id,
      fields,
    )
  }
  let h2 = ScriptedTransport::new(out.to_bytes())
  serve_plain_transport(select, h2, Config::new())
  let h2_response = @utf8.decode_lossy(h2.written())
  assert_true(h2_response.contains("books-catalog"))
  assert_true(h2_response.contains("default-catalog"))
}
