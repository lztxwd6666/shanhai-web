///|
async test "drip-fed absolute request keeps the slash in a query at the root" {
  let app = @web.App::new()
    .try_get("/", req => @web.Response::text(req.query_or("next", "missing")))
    .try_get("/notes", _ => @web.Response::text("notes"))
  let raw = b"GET http://example.org?next=/notes?sort=asc HTTP/1.1\r\nHost: example.org\r\n\r\n"
  let drip = DripTransport::new(raw)
  let conn = Connection::new(drip)
  serve_connection(app, conn, Config::new())
  let result = @utf8.decode_lossy(drip.output.to_bytes())
  assert_true(result.has_suffix("\r\n\r\n/notes?sort=asc"), msg=result)
}

///|
async test "a pipelined OPTIONS * and OPTIONS / reach different services" {
  let app = @web.App::new().try_route(@http.Options, "/", _ => {
    @web.Response::text("root")
  })
  let (output, _) = drive(
    app,
    b"OPTIONS * HTTP/1.1\r\nHost: a\r\n\r\n" +
    b"OPTIONS / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let wire = @utf8.decode_lossy(output)
  assert_true(wire.has_prefix("HTTP/1.1 204 No Content\r\n"), msg=wire)
  assert_true(wire.contains("\r\n\r\nHTTP/1.1 200 OK\r\n"), msg=wire)
  assert_true(wire.has_suffix("\r\n\r\nroot"), msg=wire)
}
