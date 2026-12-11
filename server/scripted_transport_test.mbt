///|
/// The `read_some` contract of `ScriptedTransport`: one input segment, a
/// monotonic read cursor, and end of stream once the segment is consumed.

///|
async test "read_some respects max_len and end of stream" {
  let whole : &Transport = ScriptedTransport::new(b"abc")
  assert_eq(whole.read_some(max_len=8), Some(b"abc"))
  assert_eq(whole.read_some(max_len=8), None)
  let bytewise : &Transport = ScriptedTransport::new(b"abc")
  assert_eq(bytewise.read_some(max_len=1), Some(b"a"))
  assert_eq(bytewise.read_some(max_len=1), Some(b"b"))
  assert_eq(bytewise.read_some(max_len=1), Some(b"c"))
  assert_eq(bytewise.read_some(max_len=1), None)
  let zero : &Transport = ScriptedTransport::new(b"abc")
  assert_eq(zero.read_some(max_len=0), Some(b""))
  assert_eq(zero.read_some(max_len=3), Some(b"abc"))
  let negative : &Transport = ScriptedTransport::new(b"abc")
  assert_eq(negative.read_some(max_len=-1), Some(b""))
  assert_eq(negative.read_some(max_len=3), Some(b"abc"))
  let empty : &Transport = ScriptedTransport::new(b"")
  assert_eq(empty.read_some(max_len=8), None)
}

///|
/// The public recipe: drive the real connection loop with no socket, assert the
/// response bytes, and observe close propagation and `written` repeatability.

///|
async test "scripted transport serves a GET through the real connection loop" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("hi")) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let first = scripted.written()
  let second = scripted.written()
  assert_eq(second, first)
  let text = @utf8.decode_lossy(first)
  assert_true(text.has_prefix("HTTP/1.1 200 OK\r\n"))
  assert_true(text.has_suffix("\r\n\r\nhi"))
  assert_false(scripted.is_closed())
  conn.close()
  assert_true(scripted.is_closed())
}
