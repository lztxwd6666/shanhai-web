///|
/// An HTTP/2 `:method` that is not a valid token must be rejected, not coerced
/// to GET. Coercion let a request reach a GET route (and its authorization)
/// under a method the client never sent (RFC 9110 §9, RFC 9113 §8.3).

///|
struct H2MethodTransport {
  input : @buffer.Buffer
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn H2MethodTransport::new(input : Bytes) -> H2MethodTransport {
  { input: @buffer.from_bytes(input), pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for H2MethodTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for H2MethodTransport with fn read_some(self, max_len~) {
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
pub impl Transport for H2MethodTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for H2MethodTransport with fn close(_self) {

}

///|
fn h2_method_frames(verb : String) -> Bytes {
  let fields : Array[@http2.Field] = [
    { name: ":method", value: verb, },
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
  out.to_bytes()
}

///|
async test "an invalid :method is rejected, not coerced to GET" {
  let app = @web.App::new()
  let app = app.get("/x", _ => @web.Response::text("ok")) catch {
    _ => fail("route")
  }
  let transport = H2MethodTransport::new(h2_method_frames("BAD METHOD"))
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("bad request"), msg=wire)
  assert_false(wire.contains("ok"), msg=wire)
}

///|
async test "a registered method still reaches its route" {
  let app = @web.App::new()
  let app = app.get("/x", _ => @web.Response::text("ok")) catch {
    _ => fail("route")
  }
  let transport = H2MethodTransport::new(h2_method_frames("GET"))
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("ok"), msg=wire)
}
