///|
/// A suspending transport write must not truncate an already-dispatched
/// response.
///
/// A real socket write can block (a slow peer, a full send buffer). `write_all`
/// sleeps here to force the cancellation to land in the middle of the response
/// write, which is exactly why the write runs protected.

///|
struct SlowWriteTransport {
  input : Bytes
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn SlowWriteTransport::new(input : Bytes) -> SlowWriteTransport {
  { input, pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for SlowWriteTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for SlowWriteTransport with fn read_some(self, max_len~) {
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
pub impl Transport for SlowWriteTransport with fn write_all(self, data) {
  // A suspending write: the socket is not accepting bytes right now.
  @async.sleep(5)
  self.output.write_bytesview(data)
}

///|
pub impl Transport for SlowWriteTransport with fn close(_self) {

}

///|
/// Poll until `cond` holds, yielding to the server task in between.
async fn h2_wb_wait_until(cond : () -> Bool, timeout_ms : Int32) -> Bool {
  let mut waited = 0
  while waited < timeout_ms {
    if cond() {
      return true
    }
    @async.sleep(5)
    waited = waited + 5
  }
  cond()
}

///|
/// The DATA payload of a server-to-client byte stream, as text.
fn h2_wb_data_body_of(bytes : Bytes) -> String {
  let out = @buffer.Buffer()
  let mut pos = 0
  while pos < bytes.length() {
    let parsed = @http2.parse_frame(bytes[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Data {
          out.write_bytesview(frame.payload)
        }
        pos = pos + used
      }
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
async test "h2 in-flight response survives a suspending write" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let app = app.get("/slow", _ => {
    entered.val = true
    @async.sleep(100)
    @web.Response::text("done")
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
    @http2.Field::{ name: ":path", value: "/slow", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    block,
  )
  let script = SlowWriteTransport::new(out.to_bytes())
  let transport : &Transport = script
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_h2(app, transport) catch {
          _ => ()
        }
      })
      assert_true(
        h2_wb_wait_until(fn() { entered.val }, 2_000),
        msg="handler never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("serve_h2 did not stop after cancellation")
  }
  assert_true(
    h2_wb_data_body_of(script.output.to_bytes()).contains("done"),
    msg="the protected write lost the response body",
  )
}
