///|
/// A SETTINGS frame produces no event, but it is consumed. The driver must then
/// parse the next buffered frame instead of reading the socket, or a client
/// that coalesces SETTINGS and HEADERS in one segment stalls until it sends
/// more bytes (a real hang, not just a test artifact).

///|
struct BufferedTransport {
  input : @buffer.Buffer
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn BufferedTransport::new(input : Bytes) -> BufferedTransport {
  { input: @buffer.from_bytes(input), pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for BufferedTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for BufferedTransport with fn read_some(self, max_len~) {
  let remaining = self.input.length() - self.pos
  if remaining <= 0 {
    return None
  }
  let take = if remaining < max_len { remaining } else { max_len }
  let out = self.input.to_bytes()[self.pos:self.pos + take].to_owned()
  self.pos = self.pos + take
  Some(out)
}

///|
pub impl Transport for BufferedTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for BufferedTransport with fn close(_self) {

}

///|
async test "coalesced SETTINGS and HEADERS are both processed" {
  let app = @web.App::new()
  let app = app.get("/x", _ => @web.Response::text("hello")) catch {
    _ => fail("route")
  }
  let fields : Array[@http2.Field] = [
    { name: ":method", value: "GET", },
    { name: ":scheme", value: "https", },
    { name: ":authority", value: "a", },
    { name: ":path", value: "/x", },
  ]
  let block = @http2.encode_fields(fields)
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    block,
  )
  let transport = BufferedTransport::new(out.to_bytes())
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("hello"), msg=wire)
}

///|
/// A regression for the h2c livelock: the old sniffer handed the driver only
/// the first 14 preface bytes. `next()` then reported "needs more bytes"
/// without consuming any, and the driver re-entered the loop because
/// `buffered() > 0`, spinning at 100% CPU and never reading the socket.
/// Feeding the short prefix on purpose pins the progress rule.
async test "a short prefix does not spin the driver" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("progress")) catch {
    _ => fail("route")
  }
  let full = h2_preface_and_headers()
  // The driver gets a 14-byte prefix, as the old sniffer produced, and the
  // rest of the stream is still on the transport.
  let transport = BufferedTransport::new(full[14:].to_owned())
  let t : &Transport = transport
  @async.with_timeout(2_000, async fn() {
    serve_h2_with_prefix(app, t, full[:14].to_owned()) catch {
      _ => ()
    }
  }) catch {
    _ => fail("driver spun without reading the rest of the preface")
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("progress"), msg=wire)
}
