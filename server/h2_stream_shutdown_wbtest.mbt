///|
/// A cancelled HTTP/2 stream producer stops at its next await instead of
/// running until the process deadline, and does not write END_STREAM.
///
/// The producer runs outside the shields (they cover dispatch and the fixed
/// response write), driven by `handle_cancellation`.

///|
struct H2StreamShutdownTransport {
  input : Bytes
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn H2StreamShutdownTransport::new(input : Bytes) -> H2StreamShutdownTransport {
  { input, pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for H2StreamShutdownTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for H2StreamShutdownTransport with fn read_some(
  self,
  max_len~,
) {
  if self.pos < self.input.length() {
    let end = if self.pos + max_len < self.input.length() {
      self.pos + max_len
    } else {
      self.input.length()
    }
    let out = self.input[self.pos:end].to_owned()
    self.pos = end
    Some(out)
  } else {
    @async.sleep(10_000)
    None
  }
}

///|
pub impl Transport for H2StreamShutdownTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for H2StreamShutdownTransport with fn close(_self) {

}

///|
/// Whether any DATA frame in the stream carries END_STREAM.
fn h2_has_end_stream(bytes : Bytes) -> Bool {
  let mut pos = 0
  while pos < bytes.length() {
    let parsed = @http2.parse_frame(bytes[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Data &&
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
async test "a cancelled h2 stream producer stops" {
  let app = @web.App::new()
  let ticks = @ref.Ref(0)
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      for ;; {
        @web.BodySink::write(sink, b"tick")
        ticks.val = ticks.val + 1
        @async.sleep(100)
      }
    })
  }) catch {
    _ => fail("route")
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(
    out,
    @http2.FrameType::Settings,
    0,
    0,
    @http2.encode_settings([]),
  )
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "GET", },
    @http2.Field::{ name: ":scheme", value: "https", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: ":path", value: "/sse", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    block,
  )
  let script = H2StreamShutdownTransport::new(out.to_bytes())
  let transport : &Transport = script
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_h2(app, transport) catch {
          _ => ()
        }
      })
      assert_true(
        h2_wb_wait_until(fn() { ticks.val >= 1 }, 2_000),
        msg="producer never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("cancelled h2 producer did not stop")
  }
  assert_true(ticks.val < 10, msg="ticks=\{ticks.val}")
  assert_false(
    h2_has_end_stream(script.output.to_bytes()),
    msg="a truncated stream must not claim END_STREAM",
  )
}
