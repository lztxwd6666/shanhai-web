///|
test "buffered client response consumes one stream and preserves following frames" {
  let writer = @buffer.Buffer()
  writer.write_bytesview(encode_headers(1, 103, [], end_stream=false))
  writer.write_bytesview(
    encode_headers(
      1,
      200,
      [Field::{ name: "content-type", value: "text/plain", }],
      end_stream=false,
    ),
  )
  writer.write_bytesview(encode_data(1, b"book"[:], end_stream=false))
  writer.write_bytesview(encode_data(1, b"s"[:], end_stream=true))
  writer.write_bytesview(encode_headers(3, 204, [], end_stream=true))
  let bytes = writer.to_bytes()
  let mut consumed = 0
  let frames = []
  while consumed < bytes.length() {
    guard parse_frame(bytes[consumed:], max_frame_size=16384)
      is Parsed::Frame(frame, used) else {
      fail("expected a complete frame")
    }
    frames.push(frame)
    consumed += used
  }
  let decoder = Decoder::new()
  let response = decoder.decode_client_buffered_response(
    frames,
    stream_id=1,
    verb=Get,
    max_frames=4,
    max_body_bytes=5,
  )
  assert_eq(response.head.status, 200)
  assert_eq(response.body, b"books")
  assert_eq(response.consumed_frames, 4)
  for (frame_budget, body_budget) in [(3, 5), (4, 4)] {
    let limited = try {
      ignore(
        Decoder::new().decode_client_buffered_response(
          frames,
          stream_id=1,
          verb=Get,
          max_frames=frame_budget,
          max_body_bytes=body_budget,
        ),
      )
      false
    } catch {
      Http2Error::Stream(1, code, _) => code == error_cancel()
      _ => false
    }
    assert_true(limited)
  }
}

///|
fn buffered_length_fixture(
  verb : @http.Method,
  status : Int32,
  declared : String,
  content : Bytes,
) -> ClientBufferedResponse raise {
  let heads = encode_headers(
    1,
    status,
    [Field::{ name: "content-length", value: declared, }],
    end_stream=content.is_empty(),
  )
  let frames = []
  guard parse_frame(heads[:], max_frame_size=16384) is Parsed::Frame(head, _) else {
    fail("expected HEADERS")
  }
  frames.push(head)
  if !content.is_empty() {
    let wire = encode_data(1, content[:], end_stream=true)
    guard parse_frame(wire[:], max_frame_size=16384) is Parsed::Frame(data, _) else {
      fail("expected DATA")
    }
    frames.push(data)
  }
  Decoder::new().decode_client_buffered_response(
    frames,
    stream_id=1,
    verb~,
    max_frames=2,
    max_body_bytes=16,
  )
}

///|
test "buffered body length checks ordinary response metadata" {
  assert_eq(buffered_length_fixture(Get, 200, "5", b"books").body, b"books")
  assert_eq(buffered_length_fixture(Get, 200, "0", b"").body, b"")
  let mismatch = try {
    ignore(buffered_length_fixture(Get, 200, "6", b"books"))
    false
  } catch {
    Http2Error::Stream(1, code, _) => code == error_protocol()
    _ => false
  }
  assert_true(mismatch)
}

///|
test "buffered HEAD and 304 keep representation length without reading a body" {
  for (verb, status) in [(@http.Head, 200), (@http.Get, 304)] {
    let response = buffered_length_fixture(verb, status, "5", b"")
    assert_eq(response.body, b"")
    assert_eq(response.head.fields.map(f => (f.name, f.value)), [
      ("content-length", "5"),
    ])
  }
}
