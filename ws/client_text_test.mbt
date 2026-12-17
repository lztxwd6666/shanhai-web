///|
test "WebSocket client text emits the RFC masked Hello frame" {
  assert_eq(
    encode_client_text("Hello", mask=b"\x37\xFA\x21\x3D"),
    b"\x81\x85\x37\xFA\x21\x3D\x7F\x9F\x4D\x51\x58",
  )
}

///|
test "WebSocket client text preserves a multilingual message" {
  let text = "こんにちは, café"
  let wire = encode_client_text(text, mask=b"\xE1\x72\x53\x9C")
  guard decode(wire[:], is_client=true) is Decoded::Frame(frame, consumed) else {
    fail("expected a masked client text frame")
  }
  assert_eq(consumed, wire.length())
  assert_true(frame.fin && frame.opcode == Text)
  assert_false(frame.rsv1 || frame.rsv2 || frame.rsv3)
  assert_eq(@utf8.decode(frame.payload), text)
}
