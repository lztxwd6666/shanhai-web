///|
async fn consume_cursor_fixture(
  bytes : Bytes,
  max_bytes~ : Int32 = 128,
  keep_reading~ : Bool = true,
) -> (ClientEventEnd, String?, Array[String]) {
  let mut pending = Some(bytes)
  let delivered = []
  let (reason, cursor) = consume_client_events_with_cursor(
    read=_ => {
      let chunk = pending
      pending = None
      chunk
    },
    on_event=event => {
      delivered.push(event.data)
      keep_reading
    },
    max_bytes~,
  )
  (reason, cursor, delivered)
}

///|
async test "SSE EOF cursor distinguishes reset unchanged and unfinished blocks" {
  let (ending, cursor, delivered) = consume_cursor_fixture(
    b"id: edition-7\ndata: Trees\n\nid:\n\n",
  )
  assert_true(ending is EndOfInput)
  assert_eq(cursor, Some(""))
  assert_eq(delivered, ["Trees"])
  let (_, cursor, _) = consume_cursor_fixture(b"data: Trees\n\n")
  assert_eq(cursor, None)
  let (_, cursor, delivered) = consume_cursor_fixture(
    b"id: edition-7\ndata: Trees\n\nid:\n",
  )
  assert_eq(cursor, Some("edition-7"))
  assert_eq(delivered, ["Trees"])
  let (_, cursor, delivered) = consume_cursor_fixture(b"id: edition-8\n\n")
  assert_eq(cursor, Some("edition-8"))
  assert_eq(delivered, [])
}

///|
async test "SSE EOF cursor is withheld on callback stop or byte budget" {
  let same_chunk = b"id: edition-7\ndata: Trees\n\nid:\n\n"
  let (ending, cursor, _) = consume_cursor_fixture(
    same_chunk,
    keep_reading=false,
  )
  assert_true(ending is StoppedByConsumer)
  assert_eq(cursor, None)
  let (ending, cursor, _) = consume_cursor_fixture(
    same_chunk,
    max_bytes=same_chunk.length(),
  )
  assert_true(ending is ByteLimitReached)
  assert_eq(cursor, None)
}

///|
async test "SSE inherited cursor is not a new EOF update" {
  let mut pending = Some(b"data: inherited\n\nid: future\n")
  let ids = []
  let (ending, cursor) = consume_client_events_with_cursor(
    read=_ => {
      let chunk = pending
      pending = None
      chunk
    },
    on_event=event => {
      ids.push(event.id)
      true
    },
    max_bytes=128,
    initial_id="saved",
  )
  assert_true(ending is EndOfInput)
  assert_eq(ids, ["saved"])
  assert_eq(cursor, None)
}
