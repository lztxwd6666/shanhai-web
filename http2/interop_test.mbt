///|
/// A decode of the exact header block hyper-h2's encoder produces for a minimal
/// request. Keeping it here means a change to the decoder is checked against an
/// independent implementation's output, not only against the RFC's examples.
test "decode a block from an independent encoder" {
  let block = b"\x82\x86\x41\x8b\x08\x9d\x5c\x0b\x81\x70\xdc\x08\x99\x69\xbf\x84"
  let decoder = Decoder::new()
  let fields = decoder.decode(block) catch {
    HpackError::BadIndex => fail("bad index")
    HpackError::Truncated => fail("truncated")
    HpackError::BadHuffman => fail("bad huffman")
    HpackError::TooLarge => fail("too large")
    HpackError::BadBlock(m) => fail("bad block: " + m)
  }
  assert_eq(fields.length(), 4)
  assert_eq(fields[0].name, ":method")
  assert_eq(fields[0].value, "GET")
  assert_eq(fields[1].name, ":scheme")
  assert_eq(fields[1].value, "http")
  assert_eq(fields[2].name, ":authority")
  assert_eq(fields[3].name, ":path")
  assert_eq(fields[3].value, "/")
}

///|
test "large response fields use contiguous continuation frames" {
  let value = "a".repeat(29_000)
  let wire = encode_headers(
    1,
    200,
    [{ name: "X-Example", value, }],
    end_stream=true,
  )
  let first = parse_frame(wire[:], max_frame_size=default_max_frame_size)
  let (head, used) = match first {
    Frame(frame, used) => (frame, used)
    Incomplete => fail("missing response HEADERS")
  }
  assert_eq(head.header.kind, FrameType::Headers)
  assert_eq(head.header.stream_id, 1)
  assert_eq(head.header.flags, flag_end_stream())
  let rest = parse_frame(wire[used:], max_frame_size=default_max_frame_size)
  let (continuation, rest_used) = match rest {
    Frame(frame, used) => (frame, used)
    Incomplete => fail("missing CONTINUATION")
  }
  assert_eq(continuation.header.kind, FrameType::Continuation)
  assert_eq(continuation.header.stream_id, 1)
  assert_eq(continuation.header.flags, flag_end_headers())
  assert_eq(used + rest_used, wire.length())
  let block = @buffer.Buffer()
  block.write_bytesview(head.payload)
  block.write_bytesview(continuation.payload)
  let fields = Decoder::new().decode(block.to_bytes())
  assert_eq(fields[0].name, ":status")
  assert_eq(fields[0].value, "200")
  assert_eq(fields[1].name, "x-example")
  assert_eq(fields[1].value, value)
}

///|
test "server settings advertise the effective decoded field limit" {
  let wire = server_settings_frame()
  guard parse_frame(wire[:], max_frame_size=default_max_frame_size)
    is Frame(frame, _used) else {
    fail("missing server SETTINGS")
  }
  assert_eq(frame.header.kind, FrameType::Settings)
  let settings = decode_settings(frame.payload)
  assert_true(
    settings.any(fn(setting) {
      setting.id == setting_max_header_list_size() &&
      setting.value == max_header_list_size
    }),
  )
}
