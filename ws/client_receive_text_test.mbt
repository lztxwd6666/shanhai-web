///|
test "WebSocket client text resumes a partial frame and leaves the next one unread" {
  let first = b"\x81\x05books"
  let wire = first + b"\x81\x07catalog"
  assert_eq(decode_client_text(wire[:4]), None)
  guard decode_client_text(wire[:]) is Some((data, consumed)) else {
    fail("expected first text message")
  }
  assert_eq(data, "books")
  assert_eq(consumed, first.length())
  assert_eq(decode_client_text(wire[consumed:]), Some(("catalog", 9)))
}

///|
test "WebSocket client text decodes multilingual UTF-8 from a server frame" {
  let text = "本と café"
  let payload = @utf8.encode(text)
  let wire = encode({
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload,
  })
  assert_eq(decode_client_text(wire[:]), Some((text, wire.length())))
}
