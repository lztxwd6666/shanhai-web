///|
/// An HTTP/2 scripted transport: it yields the scripted bytes and then blocks
/// like a real peer that has sent its request and is waiting for the response.
/// Everything the server writes is recorded for frame-level assertions.
struct H2ShutdownTransport {
  input : Bytes
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn H2ShutdownTransport::new(input : Bytes) -> H2ShutdownTransport {
  { input, pos: 0, output: @buffer.Buffer(), }
}

///|
pub impl Transport for H2ShutdownTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for H2ShutdownTransport with fn read_some(self, max_len~) {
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
    // Keep the connection open: a real peer waits for the response, so the
    // cancellation must be what ends this driver.
    @async.sleep(10_000)
    None
  }
}

///|
pub impl Transport for H2ShutdownTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for H2ShutdownTransport with fn close(_self) {

}

///|
/// Poll until `cond` holds, yielding to the server task in between.
async fn h2_wait_until(cond : () -> Bool, timeout_ms : Int32) -> Bool {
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
/// A complete GET request on `stream_id`, after the preface and SETTINGS.
fn h2_shutdown_script(stream_id : Int32, target : String) -> Bytes {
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
    @http2.Field::{ name: ":path", value: target, },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    stream_id,
    block,
  )
  out.to_bytes()
}

///|
/// Stream 1 is a complete GET. Stream 3 announces a 10-byte body but sends
/// only half of it, so it must never be dispatched.
fn h2_shutdown_script_unfinished_body() -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(
    out,
    @http2.FrameType::Settings,
    0,
    0,
    @http2.encode_settings([]),
  )
  let one = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "GET", },
    @http2.Field::{ name: ":scheme", value: "https", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: ":path", value: "/one", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    one,
  )
  let three = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "https", },
    @http2.Field::{ name: ":authority", value: "a", },
    @http2.Field::{ name: ":path", value: "/three", },
    @http2.Field::{ name: "content-length", value: "10", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers(),
    3,
    three,
  )
  @http2.encode_frame(out, @http2.FrameType::Data, 0, 3, b"abcd")
  out.to_bytes()
}

///|
/// Every GOAWAY frame in a server-to-client byte stream, in wire order.
fn h2_goaways(bytes : Bytes) -> Array[@http2.Goaway] {
  let out : Array[@http2.Goaway] = []
  let mut pos = 0
  while pos < bytes.length() {
    let parsed = @http2.parse_frame(bytes[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Goaway {
          let goaway = @http2.decode_goaway(frame.payload) catch { _ => break }
          out.push(goaway)
        }
        pos = pos + used
      }
    }
  }
  out
}

///|
/// The DATA payload of a server-to-client byte stream, as text.
fn h2_data_body_of(bytes : Bytes) -> String {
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
/// A shutdown cancellation sends exactly one GOAWAY with NO_ERROR, covering
/// the stream that was actually dispatched.
async test "cancellation sends GOAWAY with NO_ERROR" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let app = app.get("/slow", _ => {
    entered.val = true
    @async.sleep(200)
    @web.Response::text("done")
  }) catch {
    _ => fail("route")
  }
  let script = H2ShutdownTransport::new(h2_shutdown_script(1, "/slow"))
  let transport : &Transport = script
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_h2(app, transport) catch {
          _ => ()
        }
      })
      assert_true(
        h2_wait_until(fn() { entered.val }, 2_000),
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
  let goaways = h2_goaways(script.output.to_bytes())
  match goaways {
    [goaway] => {
      assert_eq(goaway.error_code, @http2.error_no_error(), msg="not NO_ERROR")
      assert_eq(goaway.last_stream_id, 1)
    }
    _ => fail("expected exactly one GOAWAY, got \{goaways.length()}")
  }
}
