///|
/// RFC 9110 §10.1.1: `100-continue` is an HTTP/1.1 expectation. A server that
/// receives it on an HTTP/1.0 request MUST ignore it — sending an interim
/// `HTTP/1.1 100 Continue` to a 1.0 peer is a protocol error.

///|
async test "HTTP/1.0 does not receive an interim 100 Continue" {
  let app = @web.App::new()
  let app = app.post("/p", _ => @web.Response::text("ok")) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /p HTTP/1.0\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 0\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_false(out.contains("100 Continue"), msg=out)
  assert_true(out.has_prefix("HTTP/1.0 200"), msg=out)
}
