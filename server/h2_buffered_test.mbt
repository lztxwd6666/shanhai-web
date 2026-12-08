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
