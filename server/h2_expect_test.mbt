///|
fn h2_expect_head(length : Int32?, expectation : String) -> Bytes {
  let wire = h2_upload_prelude()
  let fields = h2_post_head("/save", length.unwrap_or(0))
  if length is None {
    ignore(fields.pop())
  }
  fields.push(@http2.Field::{ name: "expect", value: expectation, })
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers(),
    1,
    @http2.encode_fields(fields),
  )
  wire.to_bytes()
}

///|
fn h2_expect_statuses(output : Bytes) -> Array[(String, Bool)] raise {
  let result = []
  for frame in h2_written_frames(output) {
    if frame.header.kind is Headers && frame.header.stream_id == 1 {
      for field in @http2.Decoder::new().decode(frame.payload) {
        if field.name == ":status" {
          result.push(
            (field.value, (frame.header.flags & @http2.flag_end_stream()) != 0),
          )
        }
      }
    }
  }
  result
}

///|
async test "h2 continues a waiting client before DATA, with and without Content-Length" {
  let app = @web.App::new().try_post("/save", req => {
    @web.Response::bytes(req.body())
  })
  for length in [Some(3), None] {
    let gate = UploadGate::new(
      h2_expect_head(length, "100-continue"),
      @http2.encode_data(1, b"abc", end_stream=true),
      fn(out) { h2_response_status(out, 1) == Some("100") },
    )
    serve_h2(app, gate)
    assert_true(gate.observed, msg="client had to send the body first")
    let output = gate.output.to_bytes()
    assert_eq(h2_expect_statuses(output), [("100", false), ("200", false)])
    assert_eq(h2_upload_body(output, 1), b"abc")
  }
}

///|
async test "h2 can answer a known over-limit or unsupported expectation without DATA" {
  let ran = @ref.Ref(false)
  let app = @web.App::new().try_post(
    "/save",
    _ => {
      ran.val = true
      @web.Response::text("accepted")
    },
    streaming=true,
    body_limit=3L,
  )
  for
    (length, expectation, status) in [
      (4, "100-continue", "413"),
      (3, "example", "417"),
    ] {
    let transport = ScriptedTransport::new(
      h2_expect_head(Some(length), expectation),
    )
    serve_h2(app, transport)
    assert_eq(h2_expect_statuses(transport.written()), [(status, true)])
  }
  assert_false(ran.val)
}
