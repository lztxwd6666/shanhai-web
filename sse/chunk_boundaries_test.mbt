///|
test "ordinary SSE events agree across every single byte split" {
  let wire = @utf8.encode(
    ": catalog\r\nid: edition-1\r\nevent: update\r\ndata: café\r\ndata: tea\r\n\r\ndata: maps\n\n",
  )
  // Independently evaluated by scripts/check_sse_chunk_fixture.py.
  let expected = [
    ("update", "café\ntea", "edition-1"),
    ("message", "maps", "edition-1"),
  ]
  for split in 0..<=wire.length() {
    let decoder = EventDecoder::new()
    let received = []
    for event in decoder.feed(wire[:split]) {
      received.push((event.kind, event.data, event.id))
    }
    for event in decoder.feed(wire[split:]) {
      received.push((event.kind, event.data, event.id))
    }
    assert_eq(received, expected)
  }
}
