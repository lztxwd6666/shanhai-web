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
fn h2_request_frames(verb : String, path : String) -> Bytes {
  let fields : Array[@http2.Field] = [
    { name: ":method", value: verb, },
    { name: ":scheme", value: "https", },
    { name: ":authority", value: "a", },
    { name: ":path", value: path, },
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
fn h2_stream_frames() -> Bytes {
  h2_request_frames("GET", "/sse")
}

///|
/// The frames the server wrote, in order.
fn h2_written_frames(wire : Bytes) -> Array[@http2.Frame] {
  let frames = []
  let mut pos = 0
  while pos < wire.length() {
    let parsed = @http2.parse_frame(wire[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        frames.push(frame)
        pos = pos + used
      }
    }
  }
  frames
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

///|
/// A `HEAD` response describes the body a `GET` would return. The producer
/// must not run: it would read a file or spend a request's worth of work on
/// bytes that never reach the peer.
async test "HEAD ends an h2 stream without DATA" {
  let ran = @ref.Ref(0)
  let app = @web.App::new()
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      ran.val = ran.val + 1
      @web.BodySink::write(sink, b"never")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let transport = H2StreamTransport::new(h2_request_frames("HEAD", "/sse"))
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  assert_eq(ran.val, 0)
  let frames = h2_written_frames(transport.output.to_bytes())
  let mut saw_headers = false
  for frame in frames {
    if frame.header.kind is @http2.FrameType::Data {
      fail("a HEAD response must not carry DATA")
    }
    if frame.header.kind is @http2.FrameType::Headers &&
      frame.header.stream_id == 1 {
      saw_headers = true
      assert_true(
        (frame.header.flags & @http2.flag_end_stream()) != 0,
        msg="HEADERS must end the stream",
      )
    }
  }
  assert_true(saw_headers, msg="no HEADERS frame")
}

///|
/// A bodyless status has no body, so its producer must not run either.
async test "a bodyless status runs no h2 producer" {
  let ran = @ref.Ref(0)
  let app = @web.App::new()
  let app = app.get("/empty", _ => {
    @web.Response::stream(async fn(sink) {
      ran.val = ran.val + 1
      @web.BodySink::write(sink, b"never")
      @web.BodySink::end(sink)
    }).status(204)
  }) catch {
    _ => fail("route")
  }
  let transport = H2StreamTransport::new(h2_request_frames("GET", "/empty"))
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  assert_eq(ran.val, 0)
  let frames = h2_written_frames(transport.output.to_bytes())
  for frame in frames {
    if frame.header.kind is @http2.FrameType::Data {
      fail("a bodyless response must not carry DATA")
    }
  }
}
