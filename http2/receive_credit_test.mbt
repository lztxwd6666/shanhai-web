///|
test "each SETTINGS consumed in one read needs its own acknowledgement" {
  let wire = @buffer.Buffer()
  wire.write_bytesview(flow_preface([]))
  encode_frame(
    wire,
    Settings,
    0,
    0,
    encode_settings([{ id: setting_initial_window_size(), value: 4096, }]),
  )
  wire.write_bytesview(flow_headers(1))
  let conn = Http2Conn::new()
  conn.feed(wire.to_bytes())
  guard conn.next() is Some(Headers(_)) else { fail("missing request") }
  assert_eq(conn.send_credit(1), 4096)
  assert_true(conn.take_settings_to_ack())
  assert_true(conn.take_settings_to_ack())
  assert_false(conn.take_settings_to_ack())
}

///|
test "padded DATA credits the full payload while only data reaches the reader" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  conn.feed(flow_headers_open(1))
  guard conn.next() is Some(Headers(_)) else { fail("missing request") }
  let wire = @buffer.Buffer()
  encode_frame(wire, Data, flag_padded(), 1, b"\x02hi\x00\x00")
  encode_frame(wire, Data, flag_padded() | flag_end_stream(), 1, b"\x01\x00")
  conn.feed(wire.to_bytes())
  guard conn.next() is Some(Data(data~, end=false, ..)) else {
    fail("missing first DATA")
  }
  assert_eq(data, b"hi")
  assert_eq(conn.consume_received(1, stream_id=1), (4, 4))
  assert_eq(conn.consume_received(1, stream_id=1), (1, 1))
  guard conn.next() is Some(Data(data=last, end=true, ..)) else {
    fail("missing final DATA")
  }
  assert_eq(last, b"")
  assert_eq(conn.consume_received(0, stream_id=1), (2, 2))
  assert_eq(conn.consume_received(0, stream_id=1), (0, 0))
}
