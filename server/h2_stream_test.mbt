///|
/// A streaming response (SSE, chunked download) must be driven over HTTP/2.
/// The dispatch previously only sent `wire_body`, which is empty for a stream,
/// so an SSE endpoint answered with an empty body.

///|
struct H2StreamTransport {
  input : @buffer.Buffer
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn H2StreamTransport::new(input : Bytes) -> H2StreamTransport {
  { input: @buffer.from_bytes(input), pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for H2StreamTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for H2StreamTransport with fn read_some(self, max_len~) {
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
pub impl Transport for H2StreamTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for H2StreamTransport with fn close(_self) {

}

///|
fn h2_stream_frames() -> Bytes {
  let fields : Array[@http2.Field] = [
    { name: ":method", value: "GET", },
    { name: ":scheme", value: "https", },
    { name: ":authority", value: "a", },
    { name: ":path", value: "/sse", },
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
  out.to_bytes()
}

///|
async test "a streamed response is written as DATA frames over h2" {
  let app = @web.App::new()
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"one")
      @web.BodySink::write(sink, b"two")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let transport = H2StreamTransport::new(h2_stream_frames())
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("one"), msg=wire)
  assert_true(wire.contains("two"), msg=wire)
}
