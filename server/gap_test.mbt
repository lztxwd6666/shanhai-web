///|
/// Gap tests: server-driver behavior required by RFC 9110/9112 that the
/// implementation did not provide. Every assertion is on the bytes the driver
/// puts on the wire, not on an internal value.

///|
/// Drive one request through the connection loop and return the wire bytes.
async fn gap_drive(app : @web.App, input : Bytes) -> Bytes {
  let scripted = ScriptedTransport::new(input)
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  scripted.output.to_bytes()
}

///|
/// An app with one route; a compile failure here is a broken test, not a case.
fn gap_app() -> @web.App raise {
  let app = @web.App::new()
  app.get("/ok", _ => @web.Response::text("ok"))
}

// ---------------------------------------------------------------------------
// RFC 9112 §3.2 — Host is mandatory in HTTP/1.1
// ---------------------------------------------------------------------------

///|
async test "an HTTP/1.1 request without Host is 400" {
  // RFC 9112 §3.2: a server MUST respond 400 to an HTTP/1.1 request that has no
  // Host field and no absolute-form target. Accepting one silently is a
  // host-header-injection and cache-poisoning primitive.
  let app = gap_app()
  let out = @utf8.decode_lossy(gap_drive(app, b"GET /ok HTTP/1.1\r\n\r\n"))
  assert_true(out.has_prefix("HTTP/1.1 400"), msg=out)
}

///|
async test "an HTTP/1.1 request with two Host fields is 400" {
  let app = gap_app()
  let out = @utf8.decode_lossy(
    gap_drive(app, b"GET /ok HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n"),
  )
  assert_true(out.has_prefix("HTTP/1.1 400"), msg=out)
}

///|
async test "an HTTP/1.1 request with an empty Host is 400" {
  let app = gap_app()
  let out = @utf8.decode_lossy(
    gap_drive(app, b"GET /ok HTTP/1.1\r\nHost:\r\n\r\n"),
  )
  assert_true(out.has_prefix("HTTP/1.1 400"), msg=out)
}

///|
async test "an HTTP/1.1 request with one Host still succeeds" {
  let app = gap_app()
  let out = @utf8.decode_lossy(
    gap_drive(app, b"GET /ok HTTP/1.1\r\nHost: a\r\n\r\n"),
  )
  assert_true(out.has_prefix("HTTP/1.1 200"), msg=out)
}

///|
async test "an HTTP/1.0 request without Host is accepted" {
  // RFC 9112 §3.2 exempts HTTP/1.0; requiring it would break legacy clients.
  // A 1.0 request is answered with a 1.0 status line.
  let app = gap_app()
  let out = @utf8.decode_lossy(gap_drive(app, b"GET /ok HTTP/1.0\r\n\r\n"))
  assert_true(out.has_prefix("HTTP/1.0 200"), msg=out)
}

// ---------------------------------------------------------------------------
// RFC 9110 §15.5.4 — 413, not 400, for a body over the cap
// ---------------------------------------------------------------------------

///|
async test "a body over the route cap is 413" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let out = @utf8.decode_lossy(
    gap_drive(
      app, b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
    ),
  )
  assert_true(out.has_prefix("HTTP/1.1 413"), msg=out)
}

///|
async test "a chunked body over the route cap is 413" {
  // The chunked path raised TooLarge from the decoder, which the driver mapped
  // to 400. It is the same client error as a long Content-Length and must be
  // the same status.
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let out = @utf8.decode_lossy(
    gap_drive(
      app, b"POST /tiny HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
    ),
  )
  assert_true(out.has_prefix("HTTP/1.1 413"), msg=out)
}

///|
async test "chunked decoding is bounded by the route cap, not only the default" {
  // A route that allows 4 bytes must not let a chunked body buffer 2 MiB first.
  // The cap has to reach the decoder.
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let out = @utf8.decode_lossy(
    gap_drive(
      app, b"POST /tiny HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n3\r\ndef\r\n0\r\n\r\n",
    ),
  )
  assert_true(out.has_prefix("HTTP/1.1 413"), msg=out)
}

// ---------------------------------------------------------------------------
// RFC 9112 §6.1 — no chunked coding to an HTTP/1.0 peer
// ---------------------------------------------------------------------------

///|
async test "a streamed response to HTTP/1.0 has no Transfer-Encoding" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"plain")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let out = @utf8.decode_lossy(
    gap_drive(app, b"GET /s HTTP/1.0\r\nHost: a\r\n\r\n"),
  )
  assert_false(out.contains("Transfer-Encoding"), msg=out)
}

// ---------------------------------------------------------------------------
// HEAD through the whole driver
// ---------------------------------------------------------------------------

///|
async test "a HEAD response through the driver carries no body" {
  let app = gap_app()
  let out = @utf8.decode_lossy(
    gap_drive(app, b"HEAD /ok HTTP/1.1\r\nHost: a\r\n\r\n"),
  )
  assert_true(out.has_prefix("HTTP/1.1 200"), msg=out)
  assert_true(out.has_suffix("\r\n\r\n"), msg=out)
  assert_false(out.has_suffix("ok"), msg=out)
}

// ---------------------------------------------------------------------------
// Every response carries Date
// ---------------------------------------------------------------------------

///|
async test "a driver response carries a Date header" {
  let app = gap_app()
  let out = @utf8.decode_lossy(
    gap_drive(app, b"GET /ok HTTP/1.1\r\nHost: a\r\n\r\n"),
  )
  assert_true(out.contains("Date: "), msg=out)
}

///|
async test "a driver error response carries a Date header" {
  let app = gap_app()
  let out = @utf8.decode_lossy(gap_drive(app, b"NOT A REQUEST\r\n\r\n"))
  assert_true(out.has_prefix("HTTP/1.1 400"), msg=out)
  assert_true(out.contains("Date: "), msg=out)
}
