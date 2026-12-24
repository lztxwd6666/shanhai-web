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

///|
/// Mount the same index route without rewriting its handler or its layer.
fn indexed_host_app(mount : String, label : String) -> @web.App {
  let section = @web.Layer::new("section", (req, next) => {
    next.call_or_error(req).header("X-Section", label)
  })
  @web.App::new()
  .group(mount, layers=[section])
  .try_get("", req => {
    @web.Response::text(req.matched_route_pattern().unwrap_or(""))
  })
  .done()
}

///|
async test "one group index serves both the site root and a host-specific mount" {
  let fallback = indexed_host_app("/", "home")
  let router = @web.HostRouter::new(fallback).with_host(
    "books.example",
    indexed_host_app("/catalog", "books"),
  )
  let listener = bind_test_server()
  defer listener.close()
  let peer =
    #|import http.client, sys
    #|client = http.client.HTTPConnection(sys.argv[1], timeout=3)
    #|try:
    #|    for host, path, status, section, body in [
    #|        ("books.example", "/catalog", 200, "books", b"/catalog"),
    #|        ("home.example", "/", 200, "home", b"/"),
    #|        ("books.example", "/catalog/", 404, None, b"not found"),
    #|        ("books.example", "/", 404, None, b"not found"),
    #|    ]:
    #|        client.request("GET", path, headers={"Host": host})
    #|        with client.getresponse() as reply:
    #|            actual = (reply.status, reply.getheader("X-Section"), reply.read(100))
    #|            assert actual == (status, section, body), (host, path, actual)
    #|finally:
    #|    client.close()
  @async.with_timeout(8_000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => serve_host_forever(router, listener, Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", peer, listener.local_addr().to_string()],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
    })
  })
}
