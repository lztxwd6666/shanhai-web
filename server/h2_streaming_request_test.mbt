///|
/// A route declared `streaming=true` must be able to read its body with
/// `body_stream()` on HTTP/2 too, as it can on HTTP/1.x. The HTTP/2 driver only
/// consulted `body_limit()` and buffered every body, so `body_stream()` returned
/// `None` and the route could not stream at all.

///|
async test "a streaming route receives a body stream over h2" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/up",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("no stream").status(500)
      }
      let body = payload.read_all(limit=1024) catch {
        _ => return @web.Response::text("too large").status(413)
      }
      @web.Response::bytes(body)
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/up", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: "content-length", value: "6", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    1,
    block,
  )
  @http2.encode_frame(
    out,
    @http2.FrameType::Data,
    @http2.flag_end_stream(),
    1,
    b"stream",
  )
  let transport = H2StreamTransport::new(out.to_bytes())
  let t : &Transport = transport
  serve_h2(app, t) catch {
    _ => ()
  }
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(wire.contains("stream"), msg=wire)
  assert_false(wire.contains("no stream"), msg=wire)
}

///|
/// A streaming route reads incrementally: it can take the first chunk and stop.
/// The driver must hand out data as it arrives, not only after END_STREAM.
async test "a streaming h2 route can read part of the body" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/part",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("no stream").status(500)
      }
      let first = payload.read(max_len=3) catch {
        _ => return @web.Response::text("read failed").status(500)
      }
      match first {
        Some(data) => @web.Response::bytes(data)
        None => @web.Response::text("empty").status(500)
      }
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/part", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: "content-length", value: "6", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    1,
    block,
  )
  // First DATA without END_STREAM: the handler must be able to read it before
  // the rest of the body exists.
  @http2.encode_frame(out, @http2.FrameType::Data, 0, 1, b"abc")
  let transport = H2StreamTransport::new(out.to_bytes())
  let t : &Transport = transport
  // The body never ends; a driver that waits for END_STREAM before dispatching
  // never answers, so a bounded run that sees the echoed prefix proves the
  // handler ran on the first chunk.
  let _ = @async.with_timeout_opt(2_000, async fn() {
    serve_h2(app, t) catch {
      _ => ()
    }
  })
  let wire = @utf8.decode_lossy(transport.output.to_bytes())
  assert_true(
    wire.contains("abc"),
    msg="handler did not run on the first chunk",
  )
}
