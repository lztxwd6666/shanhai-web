///|
fn h2_response_lengths(wire : Bytes, id : Int32) -> Array[String] raise {
  let values = []
  for frame in h2_written_frames(wire) {
    if frame.header.kind is Headers && frame.header.stream_id == id {
      let fields = @http2.Decoder::new().decode(frame.payload)
      for field in fields {
        if field.name == "content-length" {
          values.push(field.value)
        }
      }
    }
  }
  values
}

///|
async test "buffered h2 GET and HEAD carry the same representation byte length" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("Café"))
    .try_get("/empty", _ => @web.Response::new(200))
  for
    (verb, path, length, expected) in [
      ("GET", "/catalog", "5", b"Caf\xc3\xa9"),
      ("HEAD", "/catalog", "5", b""),
      ("GET", "/empty", "0", b""),
      ("HEAD", "/empty", "0", b""),
    ] {
    let transport = H2StreamTransport::new(h2_request_frames(verb, path))
    serve_h2(app, transport)
    let wire = transport.output.to_bytes()
    assert_eq(h2_response_status(wire, 1), Some("200"))
    assert_eq(h2_response_lengths(wire, 1), [length])
    assert_eq(h2_upload_body(wire, 1), expected)
  }
}

///|
async test "h2 preserves declared stream metadata and omits unknown or bodyless lengths" {
  let ran = @ref.Ref(0)
  let app = @web.App::new()
    .try_get("/known", _ => {
      @web.Response::stream(
        sink => {
          ran.val += 1
          @web.BodySink::write(sink, b"hello")
        },
        length=5L,
      )
    })
    .try_get("/unknown", _ => {
      @web.Response::stream(sink => {
        ran.val += 1
        @web.BodySink::write(sink, b"hello")
      })
    })
    .try_get("/empty", _ => @web.Response::no_content())
    .try_get("/unchanged", _ => @web.Response::new(304))
    .try_get("/explicit", _ => {
      @web.Response::text("hello").header("Content-Length", "5")
    })
  for
    (verb, path, status, lengths, expected) in [
      ("HEAD", "/known", "200", ["5"], b""),
      ("GET", "/known", "200", ["5"], b"hello"),
      ("HEAD", "/unknown", "200", [], b""),
      ("GET", "/unknown", "200", [], b"hello"),
      ("GET", "/empty", "204", [], b""),
      ("GET", "/unchanged", "304", [], b""),
      ("GET", "/explicit", "200", ["5"], b"hello"),
    ] {
    let transport = H2StreamTransport::new(h2_request_frames(verb, path))
    serve_h2(app, transport)
    let wire = transport.output.to_bytes()
    assert_eq(h2_response_status(wire, 1), Some(status))
    assert_eq(h2_response_lengths(wire, 1), lengths)
    assert_eq(h2_upload_body(wire, 1), expected)
  }
  assert_eq(ran.val, 2)
}

///|
async test "h2 rejection metadata matches the bounded reason bytes" {
  let app = @web.App::new().try_post(
    "/small",
    req => @web.Response::bytes(req.body()),
    body_limit=2L,
  )
  let wire = h2_upload_prelude()
  h2_upload_head(wire, 1, "/small", 3)
  wire.write_bytesview(@http2.encode_data(1, b"abc", end_stream=true))
  let transport = ScriptedTransport::new(wire.to_bytes())
  serve_h2(app, transport)
  let response = transport.written()
  let reason = b"payload too large"
  assert_eq(h2_response_status(response, 1), Some("413"))
  assert_eq(h2_upload_body(response, 1), reason)
  assert_eq(h2_response_lengths(response, 1), [reason.length().to_string()])
}
