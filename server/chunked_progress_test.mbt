///|
/// A chunked body larger than one socket read must complete.
///
/// `decode_chunked` restarted at offset 0 on every refill, so a chunk bigger
/// than the 8 KiB read size was re-decoded from the beginning forever and the
/// request never completed. This chunk is 0x20000 (128 KiB) and the scripted
/// transport hands it back in socket-sized pieces.
async test "chunked body larger than one read completes" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let n = 131072
  let body = @buffer.Buffer()
  body.write_string_utf8("20000\r\n")
  for _ in 0..<n {
    body.write_byte(b'x')
  }
  body.write_string_utf8("\r\n0\r\n\r\n")
  let head = b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"
  let scripted = ScriptedTransport::new(head + body.to_bytes())
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 200 OK"), msg=text[:80])
  assert_true(text.length() > n, msg="got \{text.length()}")
}

///|
/// Several independently framed chunks reassemble across read boundaries.
async test "multiple chunked pieces reassemble" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let body = @buffer.Buffer()
  for _ in 0..<3 {
    body.write_string_utf8("1388\r\n")
    for _ in 0..<5000 {
      body.write_byte(b'y')
    }
    body.write_string_utf8("\r\n")
  }
  body.write_string_utf8("0\r\n\r\n")
  let head = b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"
  let scripted = ScriptedTransport::new(head + body.to_bytes())
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  conn.close()
  let text = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 200 OK"), msg=text[:80])
  assert_true(text.length() > 15000, msg="got \{text.length()}")
}
