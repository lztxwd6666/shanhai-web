///|
/// A transport that delivers one prefix and then never returns from a read.
///
/// This is the idle HTTP/2 peer: it completed the preface and then said
/// nothing. Before the idle deadline, `serve_h2_with_prefix` waited on
/// `read_some` forever, so the connection held its slot for the life of the
/// process and a graceful shutdown that waits for in-flight work never
/// finished.
struct StalledTransport {
  prefix : Bytes
  mut served : Bool
  output : @buffer.Buffer
}

///|
fn StalledTransport::new(prefix : Bytes) -> StalledTransport {
  { prefix, served: false, output: @buffer.Buffer(), }
}

///|
pub impl Transport for StalledTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for StalledTransport with fn read_some(self, max_len~) {
  ignore(max_len)
  if !self.served {
    self.served = true
    return Some(self.prefix)
  }
  // Never yields: only the caller's deadline can end this.
  @async.sleep(60_000)
  None
}

///|
pub impl Transport for StalledTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for StalledTransport with fn close(_self) {
  ()
}

///|
/// An H2 connection whose peer goes silent must end within the idle deadline.
async test "an idle HTTP/2 connection ends on the idle deadline" {
  let app = @web.App::new()
  let transport = StalledTransport::new(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
  let started = @util.now_millis()
  @async.with_timeout(5_000, async fn() {
    serve_h2_with_prefix(app, transport, b"", idle_timeout_ms=100)
    ()
  }) catch {
    _ => fail("the connection outlived its idle deadline and the test timer")
  }
  let elapsed = @util.now_millis() - started
  assert_true(
    elapsed < 4_000L,
    msg="the idle deadline should have closed the connection, not the test timer",
  )
}
