///|
/// `Expect: 100-continue` must produce the interim response before the body is
/// read, and an unsupported expectation must be a 417 with no body read.
async test "100-continue is answered before the body" {
  let app = @web.App::new()
  let app = app.post("/up", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /up HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\nhi",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("HTTP/1.1 100 Continue\r\n\r\n"))
  assert_true(out.has_suffix("hi"))
}

///|
async test "an unsupported expectation is 417" {
  let app = @web.App::new()
  let app = app.post("/up", _ => @web.Response::text("should not run")) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /up HTTP/1.1\r\nHost: a\r\nExpect: teapot\r\nContent-Length: 2\r\n\r\nhi",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("417"))
  assert_false(out.contains("should not run"))
}

///|
async test "an absolute-form request is routed" {
  let app = @web.App::new()
  let app = app.get("/a", _ => @web.Response::text("ok")) catch {
    _ => fail("r")
  }
  let scripted = ScriptedTransport::new(
    b"GET http://example.com/a HTTP/1.1\r\nHost: example.com\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("200 OK"))
  assert_true(out.has_suffix("ok"))
}
