///|
async test "pre-dispatch early responses bypass dispatch security headers" {
  let app = @web.App::new()
    .wrap(@middleware.security_headers())
    .try_post("/tiny", _ => @web.Response::text("ok"), body_limit=4L)
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let transport : &Transport = scripted
  serve_connection(app, Connection::new(transport), Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  assert_true(out.contains("413"), msg=out)
  let lower = @util.to_lower(out)
  assert_false(lower.contains("x-content-type-options"), msg=out)
  assert_false(lower.contains("content-security-policy"), msg=out)
}
