///|
/// A streaming producer that fails must not look like a clean end of stream.
/// On HTTP/1.x that means no terminating zero chunk; on HTTP/2 it means an
/// RST_STREAM instead of a DATA frame with END_STREAM. Either terminal would
/// tell the client the truncated body is complete.

///|
/// The error the scripted producer raises, distinct from the framework's own.
suberror ProducerFail

///|
/// Whether `out` contains the chunked terminating zero chunk, `0\r\n\r\n`.
fn has_zero_chunk(out : Bytes) -> Bool {
  let needle = b"0\r\n\r\n"
  if out.length() < needle.length() {
    return false
  }
  let mut i = 0
  while i + needle.length() <= out.length() {
    let mut j = 0
    let mut all = true
    while j < needle.length() {
      if out[i + j] != needle[j] {
        all = false
      }
      j = j + 1
    }
    if all {
      return true
    }
    i = i + 1
  }
  false
}

///|
async test "a failed chunked producer does not write the terminating chunk" {
  let app = @web.App::new()
  let app = app.get("/fail", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"partial")
      raise ProducerFail
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /fail HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = scripted.output.to_bytes()
  // The bytes produced before the failure are on the wire...
  assert_true(@utf8.decode_lossy(out).contains("partial"))
  // ...but the transfer is not declared complete.
  assert_false(has_zero_chunk(out), msg="wrote a terminating zero chunk")
}

///|
async test "a producer that returns normally still ends the chunked body" {
  // The control for the failure case: the terminating chunk must still be
  // written on success, so "no terminator" specifically means failure.
  let app = @web.App::new()
  let app = app.get("/ok", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"partial")
    })
  }) catch {
    _ => fail("route")
  }
  // Keep-alive: the producer returns without closing, so the driver, not the
  // loop's close, must supply the terminator.
  let scripted = ScriptedTransport::new(b"GET /ok HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = scripted.output.to_bytes()
  assert_true(@utf8.decode_lossy(out).contains("partial"))
  assert_true(has_zero_chunk(out), msg="no terminating zero chunk on success")
}

///|
/// Whether the frame stream contains a DATA frame on `stream_id` whose
/// END_STREAM flag is set.
fn has_end_stream_data(frames : Bytes, stream_id : Int32) -> Bool {
  let mut pos = 0
  while pos < frames.length() {
    let parsed = @http2.parse_frame(frames[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Data &&
          frame.header.stream_id == stream_id &&
          (frame.header.flags & @http2.flag_end_stream()) != 0 {
          return true
        }
        pos = pos + used
      }
    }
  }
  false
}

///|
/// Whether the frame stream contains an RST_STREAM frame on `stream_id`.
fn has_rst_stream(frames : Bytes, stream_id : Int32) -> Bool {
  let mut pos = 0
  while pos < frames.length() {
    let parsed = @http2.parse_frame(frames[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::RstStream &&
          frame.header.stream_id == stream_id {
          return true
        }
        pos = pos + used
      }
    }
  }
  false
}

///|
fn h2_fail_request() -> Bytes {
  // GET /fail: no request body, END_STREAM on HEADERS.
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "GET", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/fail", },
    @http2.Field::{ name: ":authority", value: "a", },
  ])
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
async test "a failed h2 producer resets the stream instead of ending it" {
  let app = @web.App::new()
  let app = app.get("/fail", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"partial")
      raise ProducerFail
    })
  }) catch {
    _ => fail("route")
  }
  let out = drive_h2(app, H2Script::new(h2_fail_request()))
  // The partial body went out as DATA...
  assert_true(data_bytes_of(out) > 0, msg="no data")
  // ...but the stream was reset, not ended, so the client knows it is short.
  assert_false(has_end_stream_data(out, 1), msg="sent END_STREAM after failure")
  assert_true(has_rst_stream(out, 1), msg="no RST_STREAM")
}
