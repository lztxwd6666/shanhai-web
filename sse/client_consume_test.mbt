///|
async test "SSE callback consumer delivers split messages and discards an unfinished event at EOF" {
  let chunks = [b"id: 2\r\ndata: ca", b"talog\r\n\r\ndata: unfinished"]
  let received = []
  let mut reads = 0
  let result = consume_client_events(
    read=limit => {
      if reads == chunks.length() {
        None
      } else {
        let chunk = chunks[reads]
        assert_true(chunk.length() <= limit)
        reads += 1
        Some(chunk)
      }
    },
    on_event=event => {
      received.push((event.kind, event.data, event.id))
      true
    },
    max_bytes=128,
  )
  assert_true(result is EndOfInput)
  assert_eq(received, [("message", "catalog", "2")])
}

///|
async test "SSE callback consumer stops at the explicit byte budget" {
  let mut reads = 0
  let result = consume_client_events(
    read=limit => {
      assert_eq(limit, 12)
      reads += 1
      Some(b"data: book\n\n")
    },
    on_event=event => {
      assert_eq(event.data, "book")
      true
    },
    max_bytes=12,
  )
  assert_true(result is ByteLimitReached)
  assert_eq(reads, 1)
}

///|
async test "SSE callback consumer honors a stop within two coalesced events" {
  let mut calls = 0
  let mut reads = 0
  let result = consume_client_events(
    read=_ => {
      reads += 1
      Some(b"data: first\n\ndata: second\n\n")
    },
    on_event=event => {
      assert_eq(event.data, "first")
      calls += 1
      false
    },
    max_bytes=128,
  )
  assert_true(result is StoppedByConsumer)
  assert_eq(calls, 1)
  assert_eq(reads, 1)
}

///|
async test "SSE callback observes explicit ID reset without an ID-only message" {
  let chunks = [
    b"id: edition-7\ndata: caf\xc3", b"\xa9\n\nid:\n\n", b"data: notes\n\ndata: index\n\n",
  ]
  let mut reads = 0
  let received = []
  let result = consume_client_events(
    read=limit => {
      if reads == chunks.length() {
        None
      } else {
        let bytes = chunks[reads]
        assert_true(bytes.length() <= limit)
        reads += 1
        Some(bytes)
      }
    },
    on_event=event => {
      received.push((event.data, event.id))
      true
    },
    max_bytes=128,
  )
  assert_true(result is EndOfInput)
  assert_eq(received, [("café", "edition-7"), ("notes", ""), ("index", "")])
}
