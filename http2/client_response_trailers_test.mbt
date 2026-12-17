///|
test "buffered HTTP/2 response keeps final report trailers separate from headers" {
  let wire = @buffer.Buffer()
  wire.write_bytesview(
    encode_headers(
      1,
      200,
      [
        Field::{ name: "content-length", value: "5", },
        { name: "trailer", value: "server-timing", },
      ],
      end_stream=false,
    ),
  )
  wire.write_bytesview(encode_data(1, b"books"[:], end_stream=false))
  let trailer = encode_fields([
    Field::{ name: "server-timing", value: "catalog;dur=12", },
    { name: "server-timing", value: "render;dur=3", },
  ])
  encode_frame(wire, Headers, flag_end_stream(), 1, trailer[:3])
  encode_frame(wire, Continuation, flag_end_headers(), 1, trailer[3:])
  let frames = []
  let bytes = wire.to_bytes()
  let mut offset = 0
  while offset < bytes.length() {
    guard parse_frame(bytes[offset:], max_frame_size=16384)
      is Parsed::Frame(frame, used) else {
      fail("expected a complete report frame")
    }
    frames.push(frame)
    offset += used
  }
  let result = Decoder::new().decode_client_buffered_response_with_trailers(
    frames,
    stream_id=1,
    verb=Get,
    max_frames=4,
    max_body_bytes=5,
  )
  assert_eq(result.response.head.status, 200)
  assert_eq(result.response.head.fields.map(f => f.name), [
    "content-length", "trailer",
  ])
  assert_eq(result.response.body, b"books")
  assert_eq(result.response.consumed_frames, 4)
  assert_eq(result.trailers.map(f => (f.name, f.value)), [
    ("server-timing", "catalog;dur=12"),
    ("server-timing", "render;dur=3"),
  ])
  let strict = try {
    ignore(
      Decoder::new().decode_client_buffered_response(
        frames,
        stream_id=1,
        verb=Get,
        max_frames=4,
        max_body_bytes=5,
      ),
    )
    false
  } catch {
    Http2Error::Stream(1, code, _) => code == error_protocol()
    _ => false
  }
  assert_true(strict)
}
