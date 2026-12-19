///|
/// A transport that yields the scripted request then blocks (like a real socket)
/// so response writers get a chance to run, and records everything written.
struct H2Script {
  input : Bytes
  mut pos : Int32
  output : @buffer.Buffer
}

///|
fn H2Script::new(input : Bytes) -> H2Script {
  { input, pos: 0, output: @buffer.Buffer(), }
}

///|
impl Transport for H2Script with fn peer_addr(_self) {
  None
}

///|
impl Transport for H2Script with fn read_some(self, max_len~) {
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
    // Keep the connection open: a real peer waits for the response.
    @async.sleep(10_000)
    None
  }
}

///|
impl Transport for H2Script with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
impl Transport for H2Script with fn close(self) {
  ignore(self)
}

///|
fn h2_preface_and_headers() -> Bytes {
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
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/", },
    @http2.Field::{ name: ":authority", value: "a", },
  ])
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
/// A request frame that names the target twice: once with `:authority` and
/// once with a conflicting `host` field.
fn h2_preface_and_conflicting_host() -> Bytes {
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
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/", },
    @http2.Field::{ name: ":authority", value: "victim.example", },
    @http2.Field::{ name: "host", value: "attacker.example", },
  ])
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
/// Count DATA payload bytes in a frame stream.
fn data_bytes_of(frames : Bytes) -> Int32 {
  let mut pos = 0
  let mut total = 0
  while pos < frames.length() {
    let parsed = @http2.parse_frame(frames[pos:], max_frame_size=1_000_000) catch {
      _ => break
    }
    match parsed {
      @http2.Parsed::Incomplete => break
      @http2.Parsed::Frame(frame, used) => {
        if frame.header.kind is @http2.FrameType::Data {
          total = total + frame.payload.length()
        }
        pos = pos + used
      }
    }
  }
  total
}

///|
/// The DATA payload of a frame stream, as text.
fn data_body_of(frames : Bytes) -> String {
  let out = @buffer.Buffer()
  let mut pos = 0
  while pos < frames.length() {
    let parsed = @http2.parse_frame(frames[pos:], max_frame_size=1_000_000) catch {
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
/// Run the driver long enough for one response, then cancel it.
///
/// The scripted transport answers in memory (`read_some` then blocks), so the
/// 200 ms settle window is a wide margin over one in-memory response; the
/// caller's bytes are bounded by the frame lists built beside each test.
async fn drive_h2(app : @web.App, script : H2Script) -> Bytes {
  let transport : &Transport = script
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      serve_h2(app, transport) catch {
        _ => ()
      }
    })
    @async.sleep(200)
    group.return_immediately()
  })
  script.output.to_bytes()
}

///|
/// A response larger than the peer's 65535-byte window is capped at the window
/// until a WINDOW_UPDATE arrives; the server must not overrun it.
async test "a large response respects the send window" {
  let app = @web.App::new()
  let big = "x".repeat(100_000)
  let app = app.get("/", _req => @web.Response::text(big)) catch {
    _ => fail("route")
  }
  let out = drive_h2(app, H2Script::new(h2_preface_and_headers()))
  let sent = data_bytes_of(out)
  assert_true(sent > 0, msg="no data")
  assert_true(sent <= 65535, msg=sent.to_string())
}

///|
/// A small response fits in the window and is written in full.
async test "a small response is written in full" {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello")) catch {
    _ => fail("route")
  }
  let out = drive_h2(app, H2Script::new(h2_preface_and_headers()))
  assert_eq(data_bytes_of(out), 5)
}

///|
/// The `:authority` names the target, so it wins over a conflicting `Host`
/// field (RFC 9113 §8.3.1).
async test ":authority wins over a conflicting Host field" {
  let app = @web.App::new()
  let app = app.get("/", req => {
    @web.Response::text(req.header("host").unwrap_or("none"))
  }) catch {
    _ => fail("route")
  }
  let out = drive_h2(app, H2Script::new(h2_preface_and_conflicting_host()))
  assert_eq(data_body_of(out), "victim.example")
}

///|
async test "an h2 payload honors the requested read size" {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(out, @http2.FrameType::Settings, 0, 0, b"")
  let block = @http2.encode_fields([
    @http2.Field::{ name: ":method", value: "POST", },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: "/upload", },
    @http2.Field::{ name: ":authority", value: "local", },
    @http2.Field::{ name: "content-length", value: "5", },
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
    b"hello",
  )
  let app = @web.App::new().route(
    @http.Method::Post,
    "/upload",
    req => {
      guard req.body_stream() is Some(payload) else {
        return @web.Response::text("missing payload")
      }
      let first = payload.read(max_len=2)
      let second = payload.read(max_len=2)
      let last = payload.read(max_len=2)
      let eof = payload.read(max_len=2)
      if first == Some(b"he") &&
        second == Some(b"ll") &&
        last == Some(b"o") &&
        eof is None {
        @web.Response::text("ok")
      } else {
        @web.Response::text("incorrect chunks")
      }
    },
    streaming=true,
  )
  let reply = drive_h2(app, H2Script::new(out.to_bytes()))
  assert_eq(data_body_of(reply), "ok")
}
