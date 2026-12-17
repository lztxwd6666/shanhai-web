///|
test "SSE client decoder joins split UTF-8 and CRLF and retains event IDs" {
  let decoder = EventDecoder::new()
  let bytes = @utf8.encode(
    "\uFEFF: start\r\nid: 7\r\nevent: update\r\ndata: café\r\ndata: tea\r\n\r\ndata:\n\nid: 8\r\rdata: done\r\rdata: unfinished",
  )
  let received = []
  for i in 0..<bytes.length() {
    for event in decoder.feed(bytes[i:i + 1]) {
      received.push((event.kind, event.data, event.id))
    }
  }
  assert_eq(received, [
    ("update", "café\ntea", "7"),
    ("message", "", "7"),
    ("message", "done", "8"),
  ])
}

///|
test "SSE client decoder resets event type for empty event blocks" {
  let decoder = EventDecoder::new()
  assert_true(decoder.feed(b"event: skipped\n\n"[:]).is_empty())
  let received = decoder.feed(b"data: ready\n\n"[:])
  assert_eq(received.map(e => (e.kind, e.data)), [("message", "ready")])
}

///|
test "SSE client decoder applies its configured data budget across lines" {
  let decoder = EventDecoder::new(max_buffer_bytes=12)
  assert_true(decoder.feed(b"data: books\n"[:]).is_empty())
  let limited = try {
    ignore(decoder.feed(b"data: catalog\n"[:]))
    false
  } catch {
    EventDecodeError::LineLimit => true
    _ => false
  }
  assert_true(limited)
  let joined = EventDecoder::new(max_buffer_bytes=12)
  let limited = try {
    ignore(joined.feed(b"data: books\ndata: titles\n"[:]))
    false
  } catch {
    EventDecodeError::DataLimit => true
    _ => false
  }
  assert_true(limited)
}
