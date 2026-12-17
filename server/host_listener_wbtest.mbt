///|
async test "plaintext host listener dispatch selects per-request apps after protocol sniffing" {
  assert_host_transport_dispatch(false)
}

///|
async test "post-ALPN TLS dispatch selects host apps for both HTTP drivers" {
  assert_host_transport_dispatch(true)
}

///|
async fn assert_host_transport_dispatch(tls : Bool) -> Unit {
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
  if tls {
    serve_tls_transport(select, h1, Config::new(), Some("http/1.1"))
  } else {
    serve_plain_transport(select, h1, Config::new())
  }
  let h1_response = @utf8.decode_lossy(h1.written())
  assert_true(h1_response.contains("books-catalog"))
  assert_true(h1_response.contains("default-catalog"))

  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  for (id, authority) in [(1, "books.example"), (3, "other.example")] {
    let fields = @http2.encode_fields([
      { name: ":method", value: "GET", },
      { name: ":scheme", value: if tls { "https" } else { "http" }, },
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
  if tls {
    serve_tls_transport(select, h2, Config::new(), Some("h2"))
  } else {
    serve_plain_transport(select, h2, Config::new())
  }
  let h2_response = @utf8.decode_lossy(h2.written())
  assert_true(h2_response.contains("books-catalog"))
  assert_true(h2_response.contains("default-catalog"))
}

///|
async test "host TLS startup reports a registered app route failure before binding" {
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  )
  defer ctx.close()
  let bad = @web.App::new().try_route(@http.Method::Get, "bad-pattern", _ => {
    @web.Response::text("bad")
  })
  let router = @web.HostRouter::new(@web.App::new()).with_host(
    "Books.Example", bad,
  )
  let result = try {
    run_host_tls_with_context(router, ctx, config=Config::new())
    "unexpected success"
  } catch {
    StartError(message) => message
  }
  assert_eq(result, "host books.example: invalid route patterns: bad-pattern")
}
