///|
/// An over-limit request body is 413 on every protocol, not a stream reset on
/// one and a status on another. HTTP/1.x already answers 413; this pins that
/// HTTP/2 does too, after which the stream is stopped with RST_STREAM(NO_ERROR)
/// as RFC 9113 §8.1 allows for "response before the request is complete".
///
/// HTTP/3 already answers 413 (see `server/h3.mbt`); it has no runtime test here
/// because libquiche is absent on this host.

///|
async test "an h1 body over the route cap is 413" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("413"), msg=out)
  assert_false(
    out.contains("\r\n\r\nok"),
    msg="handler ran on an over-limit body",
  )
}

///|
/// The `:status` of the response HEADERS frame on `stream_id`, or `None`.
fn h2_response_status(frames : Bytes, stream_id : Int32) -> String? {
  let mut pos = 0
  while pos < frames.length() {
    let parsed = @http2.parse_frame(frames[pos:], max_frame_size=1_000_000) catch {
      _ => return None
    }
    match parsed {
      @http2.Parsed::Incomplete => return None
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Headers &&
          frame.header.stream_id == stream_id {
          let fields = @http2.Decoder::new().decode(frame.payload) catch {
            _ => return None
          }
          for field in fields {
            if field.name == ":status" {
              return Some(field.value)
            }
          }
        }
        pos = pos + used
      }
    }
  }
  None
}

///|
fn h2_oversize_body_request() -> Bytes {
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/tiny", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: "content-length", value: "11", },
  ])
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  // HEADERS without END_STREAM: a body follows.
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
    b"hello world",
  )
  out.to_bytes()
}

///|
async test "an h2 body over the route cap is 413, not a stream reset" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let out = drive_h2(app, H2Script::new(h2_oversize_body_request()))
  // The client must see an actual 413 response on the wire...
  assert_eq(h2_response_status(out, 1), Some("413"))
  // ...and the handler must not have run on the over-limit body.
  assert_false(@utf8.decode_lossy(out).contains("ok"), msg="handler ran")
}
