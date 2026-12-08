///|
/// Response-serialisation gaps at the driver layer: a bodyless status must reach
/// the wire with no body bytes even through `Connection::write_response`.

///|
async test "a 204 written by the driver has no body" {
  let app = @web.App::new()
  let app = app.get("/n", _ => {
    // A handler that mistakenly attaches content to a 204.
    @web.Response::text("must not appear").status(204)
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /n HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("must not appear"), msg=out)
  // No body framing of any kind on a 204.
  assert_false(out.contains("Content-Length"), msg=out)
}

///|
async test "a 304 written by the driver has no body" {
  let app = @web.App::new()
  let app = app.get("/nc", _ => {
    @web.Response::text("must not appear").status(304)
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /nc HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("must not appear"), msg=out)
  assert_false(out.contains("Content-Length"), msg=out)
}

///|
async test "a bodyless status does not run a stream producer" {
  // The stream body would be framed as chunked DATA; a 204 must not start it.
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"leak")
      @web.BodySink::end(sink)
    }).status(204)
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /s HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("leak"), msg=out)
  assert_false(out.contains("chunked"), msg=out)
}
