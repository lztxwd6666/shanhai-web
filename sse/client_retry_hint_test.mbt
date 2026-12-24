///|
async fn observed_retry_hints(
  chunks : Array[Bytes],
  budget~ : Int32 = 1024,
  keep_reading~ : Bool = true,
) -> Array[Int32] {
  let seen = []
  let mut index = 0
  ignore(
    consume_client_events_with_cursor(
      read=limit => {
        guard index < chunks.length() else { return None }
        let chunk = chunks[index]
        assert_true(chunk.length() <= limit)
        index += 1
        Some(chunk)
      },
      on_event=_ => keep_reading,
      on_retry_ms=n => seen.push(n),
      max_bytes=budget,
    ),
  )
  seen
}

///|
async test "retry hint is the last valid terminated ASCII-decimal line, including control-only streams" {
  let chunks = [
    b"retry: 15\r\nret", b"ry: 000260\r", b"\nretry: +4\nretry: \nretry:  3\nretry: 5 \nRetry: 12\n",
    b"retry: 99999999999999999999999x\nretry: \xef\xbc\x92\n", b"retry: 12",
  ]
  assert_eq(observed_retry_hints(chunks), [260])
  assert_eq(observed_retry_hints([b"retry: 99999999999999999999\n"]), [
    2147483647,
  ])
  assert_eq(observed_retry_hints([b"retry: 2147483647\n"]), [2147483647])
  assert_eq(observed_retry_hints([b"retry: 0\n"]), [0])
  assert_eq(observed_retry_hints([b"retry: 7.2\nretry:\n"]), [])
}

///|
async test "retry hint is not published on an exact byte budget or callback stop" {
  let message = b"retry: 500\ndata: accepted\n\n"
  assert_eq(observed_retry_hints([message], budget=message.length()), [])
  assert_eq(observed_retry_hints([message], keep_reading=false), [])
}
