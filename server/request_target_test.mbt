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
