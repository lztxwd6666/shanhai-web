///|
/// A peer that waits for an observable result before finishing its upload.
/// The fallback time limit makes a regression fail rather than hang a suite.
struct UploadGate {
  first : Bytes
  last : Bytes
  ready : (Bytes) -> Bool
  output : @buffer.Buffer
  mut stage : Int32
  mut observed : Bool
}

///|
fn UploadGate::new(
  first : Bytes,
  last : Bytes,
  ready : (Bytes) -> Bool,
) -> UploadGate {
  { first, last, ready, output: @buffer.Buffer(), stage: 0, observed: false, }
}

///|
impl Transport for UploadGate with fn read_some(self, max_len~) {
  ignore(max_len)
  self.stage = self.stage + 1
  match self.stage {
    1 => Some(self.first)
    2 => {
      self.observed = h2_wait_until(
        fn() { (self.ready)(self.output.to_bytes()) },
        500,
      )
      Some(self.last)
    }
    _ => None
  }
}

///|
impl Transport for UploadGate with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
impl Transport for UploadGate with fn peer_addr(_self) {
  None
}

///|
impl Transport for UploadGate with fn close(_self) {

}

///|
fn h2_upload_prelude() -> @buffer.Buffer {
  let wire = @buffer.Buffer()
  wire.write_bytesview(@http2.client_preface())
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  wire
}

///|
fn h2_upload_head(
  wire : @buffer.Buffer,
  id : Int32,
  path : String,
  length : Int32,
) -> Unit {
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers(),
    id,
    @http2.encode_fields(h2_post_head(path, length)),
  )
}

///|
fn h2_upload_body(wire : Bytes, id : Int32) -> Bytes {
  let body = @buffer.Buffer()
  for frame in h2_written_frames(wire) {
    if frame.header.stream_id == id && frame.header.kind is Data {
      body.write_bytesview(frame.payload)
    }
  }
  body.to_bytes()
}

///|
async test "a completed h2 upload uses its own cap without waiting for an earlier stream" {
  let echo : @web.Handler = req => @web.Response::bytes(req.body())
  let app = @web.App::new()
    .try_post("/small", echo, body_limit=2L)
    .try_post("/larger", echo, body_limit=10L)
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/small", 2)
  h2_upload_head(wire, 3, "/larger", 5)
  wire.write_bytesview(@http2.encode_data(3, b"hello", end_stream=true))
  let gate = UploadGate::new(
    wire.to_bytes(),
    @http2.encode_data(1, b"ok", end_stream=true),
    fn(output) { h2_upload_body(output, 3) == b"hello" },
  )
  serve_h2(app, gate)
  let result = gate.output.to_bytes()
  assert_eq(h2_response_status(result, 3), Some("200"))
  assert_eq(h2_upload_body(result, 3), b"hello")
  assert_eq(h2_upload_body(result, 1), b"ok")
  assert_true(gate.observed, msg="stream 3 waited on stream 1")
}

///|
async test "an h2 upload above its own route cap leaves its sibling usable" {
  let echo : @web.Handler = req => @web.Response::bytes(req.body())
  let app = @web.App::new()
    .try_post("/small", echo, body_limit=2L)
    .try_post("/larger", echo, body_limit=10L)
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/larger", 4)
  h2_upload_head(wire, 3, "/small", 3)
  wire.write_bytesview(@http2.encode_data(3, b"abc", end_stream=true))
  wire.write_bytesview(@http2.encode_data(1, b"done", end_stream=true))
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_h2(app, transport)
  assert_eq(h2_response_status(transport.written(), 3), Some("413"))
  assert_eq(h2_upload_body(transport.written(), 1), b"done")
}

///|
async test "an h2 streaming handler receives real bytes before END_STREAM or EOF" {
  let seen = @ref.Ref(false)
  let app = @web.App::new().try_post(
    "/live",
    req => {
      guard req.body_stream() is Some(body) else {
        return @web.Response::text("missing payload")
      }
      let first = body.read(max_len=2)
      seen.val = first == Some(b"ab")
      let rest = body.read_all(limit=10L)
      @web.Response::bytes(rest)
    },
    streaming=true,
    body_limit=6L,
  )
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/live", 6)
  wire.write_bytesview(@http2.encode_data(1, b"abc", end_stream=false))
  let gate = UploadGate::new(
    wire.to_bytes(),
    @http2.encode_data(1, b"def", end_stream=true),
    fn(_) { seen.val },
  )
  serve_h2(app, gate)
  assert_true(gate.observed, msg="handler waited for the entire body")
  assert_eq(h2_upload_body(gate.output.to_bytes(), 1), b"cdef")
}

///|
async test "a cancelled h2 upload is not dispatched as a completed buffered request" {
  let seen = []
  let app = @web.App::new().try_post("/save", req => {
    seen.push(req.body())
    @web.Response::bytes(req.body())
  })
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/save", 6)
  wire.write_bytesview(@http2.encode_data(1, b"abc", end_stream=false))
  wire.write_bytesview(@http2.rst_stream_frame(1, @http2.error_cancel()))
  h2_upload_head(wire, 3, "/save", 4)
  wire.write_bytesview(@http2.encode_data(3, b"done", end_stream=true))
  let transport = ScriptedTransport::new(wire.to_bytes())
  @async.with_timeout(1500, async fn() { serve_h2(app, transport) })
  assert_eq(seen, [b"done"])
  assert_eq(h2_response_status(transport.written(), 1), None)
  assert_eq(h2_upload_body(transport.written(), 3), b"done")
}

///|
async test "an idle h2 upload does not become a shorter successful request" {
  let completed : Array[Bytes] = []
  let app = @web.App::new()
    .try_post("/buffered", req => {
      completed.push(req.body())
      @web.Response::text("ok")
    })
    .try_post(
      "/live",
      req => {
        guard req.body_stream() is Some(body) else {
          return @web.Response::text("missing payload")
        }
        completed.push(body.read_all(limit=32L))
        @web.Response::text("ok")
      },
      streaming=true,
    )
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/buffered", 6)
  h2_upload_head(wire, 3, "/live", 6)
  for id in [1, 3] {
    wire.write_bytesview(@http2.encode_data(id, b"abc", end_stream=false))
  }
  let transport = StalledTransport::new(wire.to_bytes())
  @async.with_timeout(2000, async fn() {
    serve_h2_with_prefix(app, transport, b"", idle_timeout_ms=50)
  })
  assert_true(completed.is_empty())
  assert_eq(h2_response_status(transport.output.to_bytes(), 1), None)
  assert_eq(h2_response_status(transport.output.to_bytes(), 3), Some("400"))
}

///|
async test "GOAWAY covers dispatched uploads that finish in reverse order" {
  let app = @web.App::new().try_post("/echo", req => {
    @web.Response::bytes(req.body())
  })
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/echo", 3)
  h2_upload_head(wire, 3, "/echo", 5)
  wire.write_bytesview(@http2.encode_data(3, b"three", end_stream=true))
  wire.write_bytesview(@http2.encode_data(1, b"one", end_stream=true))
  let script = H2ShutdownTransport::new(wire.to_bytes())
  @async.with_timeout(4000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => serve_h2(app, script))
      assert_true(
        h2_wait_until(
          fn() {
            let output = script.output.to_bytes()
            h2_upload_body(output, 3) == b"three" &&
            h2_upload_body(output, 1) == b"one"
          },
          1500,
        ),
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  })
  let goaways = h2_goaways(script.output.to_bytes())
  assert_eq(goaways.length(), 1)
  assert_eq(goaways[0].last_stream_id, 3)
}
