///|
/// The driver must dispatch every verb, not just GET. The plaintext listener
/// adds protocol sniffing in front of the driver, which is the only place a
/// PUT could be misread; this drives the same path the listener uses.

///|
async test "a PUT request reaches a PUT route through the driver" {
  let app = @web.App::new()
  let app = app.put("/files/{key}", _ => @web.Response::no_content()) catch {
    _ => fail("route")
  }
  let input = b"PUT /files/a.txt HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\nhi"
  let scripted = ScriptedTransport::new(input)
  let transport : &Transport = scripted
  // Mirror the listener: sniff, then feed the prefix back into the driver.
  let sniffed = sniff_h2(transport)
  let (is_h2, prefix) = sniffed
  assert_false(is_h2)
  let conn = Connection::with_prefix(transport, prefix)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 204"))
}

///|
async test "a multi-byte body is written in full" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("hello, 山海")) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  // The body is exactly `hello, 山海` (13 bytes). A stray CRLF before it, or a
  // dropped final byte, makes Content-Length disagree with the wire body.
  assert_true(text.has_suffix("\r\n\r\nhello, 山海"))
  assert_false(text.has_suffix("\r\n\r\n\r\nhello, 山海"))
  assert_eq(
    text.split("\r\n\r\n").nth(1),
    Some("hello, 山海"),
    msg="head and body must be separated by exactly one blank line",
  )
}

///|
async test "set-cookie is a header, not body bytes" {
  let app = @web.App::new()
  let app = app.get("/c", _ => {
    @web.Response::text("ok").set_cookie("session=abc; Path=/")
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /c HTTP/1.1\r\nHost: x\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  let head = match out.find("\r\n\r\n") {
    Some(i) => out[:i]
    None => out
  }
  assert_true(head.contains("Set-Cookie: session=abc; Path=/"))
  assert_eq(out.split("\r\n\r\n").nth(1), Some("ok"))
}

///|
async test "an HTTP/1.0 request gets a 1.0 response and no chunked framing" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("old")) catch {
    _ => fail("route")
  }
  // A 1.0 client may send no Host at all.
  let scripted = ScriptedTransport::new(b"GET / HTTP/1.0\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.0 200 OK\r\n"))
  assert_false(text.contains("Transfer-Encoding"))
  assert_true(text.has_suffix("\r\n\r\nold"))
}
