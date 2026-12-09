///|
/// Keep-alive idleness: an idle connection is closed quietly after the idle
/// deadline, and a stalled *started* request gets a 408.

///|
/// A transport that yields a fixed prefix, then blocks forever on the next read.
struct StallAfter {
  prefix : Bytes
  mut sent : Bool
  written : @buffer.Buffer
}

///|
fn StallAfter::new(prefix : Bytes) -> StallAfter {
  { prefix, sent: false, written: @buffer.Buffer(), }
}

///|
pub impl Transport for StallAfter with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for StallAfter with fn read_some(self, max_len~) {
  if !self.sent {
    self.sent = true
    let data = if self.prefix.length() > max_len {
      self.prefix[:max_len]
    } else {
      self.prefix
    }
    Some(data.to_owned())
  } else {
    // No data, no EOF: the peer has gone quiet.
    @async.sleep(10_000)
    None
  }
}

///|
pub impl Transport for StallAfter with fn write_all(self, data) {
  self.written.write_bytesview(data)
}

///|
pub impl Transport for StallAfter with fn close(_self) {

}

///|
async test "an idle keep-alive connection is closed without a 408" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("ok")) catch {
    _ => fail("route")
  }
  let t = StallAfter::new(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = t
  let conn = Connection::new(transport)
  let config = Config::new().idle_timeout_ms(50)
  serve_connection(app, conn, config) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(t.written.to_bytes())
  // Exactly one response: the first request was served, the idle wait closed.
  assert_eq(out.split("HTTP/1.1 200 OK").count() - 1, 1)
  assert_false(out.contains("408"))
}

///|
async test "a started-but-stalled request gets 408" {
  let app = @web.App::new()
  // A partial head, then silence: bytes are buffered when the deadline fires.
  let t = StallAfter::new(b"GET / HTTP/1.1\r\nHost: a\r\n")
  let transport : &Transport = t
  let conn = Connection::new(transport)
  let config = Config::new().head_timeout_ms(50)
  serve_connection(app, conn, config) catch {
    _ => ()
  }
  assert_true(@utf8.decode_lossy(t.written.to_bytes()).contains("408"))
}
