///|
/// Multiplexed request bodies: two POSTs whose DATA frames interleave on one
/// connection. Each stream's body must be assembled only from that stream's
/// DATA frames, and a stream's body must end on *its own* END_STREAM, not on
/// any other stream's frame. The old reader ignored `stream_id`, appended every
/// DATA frame to whichever request it was assembling, and treated any HEADERS
/// (another stream's request head) as the end of the current body.
///
/// Zero-length DATA frames with END_STREAM make the bug observable without
/// interleaving partial byte content: stream 1's body is empty, so anything
/// stream 2 sends must not appear in it.

///|
fn h2_post_head(path : String, length : Int32) -> Array[@http2.Field] {
  [
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: path, },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: "content-length", value: length.to_string(), },
  ]
}

///|
async test "two interleaved h2 request bodies are not merged" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  // Stream 1: POST /echo, empty body. Stream 3: POST /echo, body "world".
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    1,
    @http2.encode_fields(h2_post_head("/echo", 0)),
  )
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    3,
    @http2.encode_fields(h2_post_head("/echo", 5)),
  )
  // Stream 3's data arrives first, then stream 1 ends, then stream 3 ends.
  @http2.encode_frame(out, @http2.FrameType::Data, 0, 3, b"world")
  @http2.encode_frame(
    out,
    @http2.FrameType::Data,
    @http2.flag_end_stream(),
    1,
    b"",
  )
  @http2.encode_frame(
    out,
    @http2.FrameType::Data,
    @http2.flag_end_stream(),
    3,
    b"",
  )
  let transport = H2StreamTransport::new(out.to_bytes())
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  // Stream 1 must answer with an EMPTY body: if it assembled stream 3's DATA,
  // its response would echo "world" too, so "world" would appear twice.
  let echo_413 = wire.split("world").count() - 1
  assert_eq(echo_413, 1, msg="stream 1 absorbed stream 3's body: \{wire}")
}

///|
/// DATA for a stream whose head is queued behind the current body must be
/// held, not dropped: after stream 1 is served, stream 3's request must still
/// see the bytes that arrived while stream 1's body was being read.
async test "another stream's early body is held and then delivered" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    1,
    @http2.encode_fields(h2_post_head("/echo", 5)),
  )
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    3,
    @http2.encode_fields(h2_post_head("/echo", 5)),
  )
  // Stream 3's body arrives while stream 1's body is still being read.
  @http2.encode_frame(
    out,
    @http2.FrameType::Data,
    @http2.flag_end_stream(),
    3,
    b"third",
  )
  @http2.encode_frame(
    out,
    @http2.FrameType::Data,
    @http2.flag_end_stream(),
    1,
    b"first",
  )
  let transport = H2StreamTransport::new(out.to_bytes())
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  // Both bodies must be echoed, exactly once each: a dropped early body
  // answers "third" with an empty body; a merged one echoes it in "first"'s
  // response too.
  assert_true(wire.contains("first"), msg=wire)
  assert_true(wire.contains("third"), msg=wire)
  assert_eq(wire.split("third").count() - 1, 1, msg=wire)
}
