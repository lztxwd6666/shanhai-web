///|
/// A transport with a known remote address, shared by two requests.
struct AddressedTransport(ScriptedTransport)

///|
pub impl Transport for AddressedTransport with fn peer_addr(_self) {
  Some("192.0.2.1:4010")
}

///|
pub impl Transport for AddressedTransport with fn read_some(self, max_len~) {
  Transport::read_some(self.0, max_len~)
}

///|
pub impl Transport for AddressedTransport with fn write_all(self, data) {
  Transport::write_all(self.0, data)
}

///|
pub impl Transport for AddressedTransport with fn close(self) {
  Transport::close(self.0)
}

///|
struct ContextGuard {}

///|
pub impl @web.Guard for ContextGuard with fn check(_self, req) {
  if req.peer_addr() != Some("192.0.2.1:4010") {
    return false
  }
  req.extensions().set("checked", req.path())
  true
}

///|
async test "guard, streamed and buffered handlers share the transport address and request context" {
  let guard_context : &@web.Guard = ContextGuard::{ }
  let respond : @web.Handler = req => {
    let body = match req.body_stream() {
      None => req.body()
      Some(stream) => stream.read_all(limit=20L)
    }
    let peer = req.peer_addr().unwrap_or("no peer")
    let checked = req.extensions().get("checked").unwrap_or("no guard")
    @web.Response::text(peer + checked + ":" + @utf8.decode_lossy(body))
  }
  let app = @web.App::new()
    .try_post("/first", respond, guards=[guard_context])
    .try_post("/second", respond, guards=[guard_context], streaming=true)
    .try_get("/third", req => {
      @web.Response::text(req.extensions().get("checked").unwrap_or("fresh"))
    })
  let scripted = ScriptedTransport::new(
    b"POST /first HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\n\r\na" +
    b"POST /second HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\n\r\nb" +
    b"GET /third HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let conn = Connection::new(AddressedTransport(scripted))
  serve_connection(app, conn, Config::new())
  let out = @utf8.decode_lossy(scripted.written())
  assert_true(out.contains("\r\n\r\n192.0.2.1:4010/first:a"), msg=out)
  assert_true(out.contains("\r\n\r\n192.0.2.1:4010/second:b"), msg=out)
  assert_true(out.has_suffix("\r\n\r\nfresh"), msg=out)
}
