///|
fn response_fixture_frame(
  kind : FrameType,
  flags : Int32,
  bytes : Bytes,
) -> Frame {
  {
    header: { length: bytes.length(), kind, flags, stream_id: 1, },
    payload: bytes,
  }
}

///|
test "client response frames preserve status and the original END_STREAM flag" {
  let decoder = Decoder::new()
  let hint = encode_fields([Field::{ name: ":status", value: "103", }])
  let early = decoder.decode_client_head_frames([
    response_fixture_frame(Headers, flag_end_headers(), hint),
  ])
  assert_eq(early.head.status, 103)
  assert_false(early.end_stream)

  let final_block = encode_fields([
    Field::{ name: ":status", value: "200", },
    { name: "content-type", value: "text/plain", },
  ])
  let final_head = decoder.decode_client_head_frames([
    response_fixture_frame(
      Headers,
      flag_end_stream(),
      final_block[:3].to_owned(),
    ),
    response_fixture_frame(
      Continuation,
      flag_end_headers(),
      final_block[3:].to_owned(),
    ),
  ])
  assert_eq(final_head.stream_id, 1)
  assert_eq(final_head.head.status, 200)
  assert_eq(final_head.head.fields.map(f => (f.name, f.value)), [
    ("content-type", "text/plain"),
  ])
  assert_true(final_head.end_stream)
}
