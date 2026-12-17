///|
test "client response DATA keeps body bytes separate from flow credit" {
  let out = @buffer.Buffer()
  let padded = b"\x02book\x00\x00"
  encode_frame(out, Data, flag_padded(), 1, padded)
  let first = out.to_bytes()
  guard parse_frame(first[:], max_frame_size=16384) is Parsed::Frame(frame, _) else {
    fail("expected padded DATA")
  }
  let body = decode_client_response_data(frame)
  assert_eq(body.stream_id, 1)
  assert_eq(body.body, b"book")
  assert_eq(body.flow_control_bytes, 7)
  assert_false(body.end_stream)
  let last = encode_data(1, b""[:], end_stream=true)
  guard parse_frame(last[:], max_frame_size=16384) is Parsed::Frame(frame, _) else {
    fail("expected empty final DATA")
  }
  let end = decode_client_response_data(frame)
  assert_eq(end.body, b"")
  assert_eq(end.flow_control_bytes, 0)
  assert_true(end.end_stream)
}
