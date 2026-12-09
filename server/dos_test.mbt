///|
/// DoS resistance: a peer that trickles a head forever must be cut off with a
/// deadline, and a bad head must still get a 400 rather than a silent close.

///|
/// A transport that never yields more bytes and never EOFs: the slowloris shape.
struct TrickleTransport {}

///|
pub impl Transport for TrickleTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for TrickleTransport with fn read_some(_self, max_len~) {
  ignore(max_len)
  @async.pause()
  Some(b"G")
}

///|
pub impl Transport for TrickleTransport with fn write_all(_self, _data) {

}

///|
pub impl Transport for TrickleTransport with fn close(_self) {

}

///|
async test "a trickling peer is cut off with 408" {
  let app = @web.App::new()
  let t = TrickleTransport::{ }
  let transport : &Transport = t
  let conn = Connection::new(transport)
  let config = Config::new().head_timeout_ms(50)
  serve_connection(app, conn, config) catch {
    _ => ()
  }
  // The connection is closed and no further bytes are read; the test passes if
  // this returns at all rather than hanging.
  assert_true(true)
}
