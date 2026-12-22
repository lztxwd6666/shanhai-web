///|
async test "live SSE delivers before EOF, then reports a finite cursor" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(2000)
  let seen : Array[String] = []
  let (stopped, cursor) = client.consume_sse_once(
    origin + "/stop?topic=books",
    max_bytes=8192,
    last_event_id="saved",
    on_event=fn(event) {
      seen.push(event.data)
      false
    },
  )
  assert_true(stopped is @sse.StoppedByConsumer)
  assert_eq(cursor, None)
  let (ended, cursor) = client.consume_sse_once(
    origin + "/finite",
    max_bytes=8192,
    on_event=fn(event) {
      seen.push(event.data)
      true
    },
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("next"))
  guard cursor is Some(id) else { fail("missing finite cursor") }
  let (resumed, next) = client.consume_sse_once(
    origin + "/resume",
    max_bytes=8192,
    last_event_id=id,
    on_event=fn(event) {
      seen.push(event.data)
      true
    },
  )
  assert_true(resumed is @sse.EndOfInput)
  assert_eq(next, Some("shelf "))
  assert_eq(seen, ["ready", "done", "resumed"])
  guard next is Some(unrepresentable) else { fail("missing resumed cursor") }
  let refused = try {
    ignore(
      client.consume_sse_once(
        origin + "/finite",
        max_bytes=8192,
        last_event_id=unrepresentable,
        on_event=fn(_) { true },
      ),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message == "SSE cursor has leading or trailing HTTP whitespace"
    _ => false
  }
  assert_true(refused)
}

///|
async test "live SSE round-trips a UTF-8 cursor then clears it" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(2000)
  let seen : Array[(String, String)] = []
  let on_event : async (@sse.ReceivedEvent) -> Bool = fn(event) {
    seen.push((event.id, event.data))
    true
  }
  let (ended, first) = client.consume_sse_once(
    origin + "/unicode",
    max_bytes=8192,
    on_event~,
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(first, Some("書架-é"))
  let (ended, unchanged) = client.consume_sse_once(
    origin + "/unchanged",
    max_bytes=8192,
    last_event_id?=first,
    on_event~,
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(unchanged, None)
  let (ended, reset) = client.consume_sse_once(
    origin + "/reset",
    max_bytes=8192,
    last_event_id?=first,
    on_event~,
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(reset, Some(""))
  let (ended, unchanged) = client.consume_sse_once(
    origin + "/no-cursor",
    max_bytes=8192,
    last_event_id?=reset,
    on_event~,
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(unchanged, None)
  assert_eq(seen, [
    ("書架-é", "first batch"),
    ("書架-é", "inherited without update"),
    ("書架-é", "after resume"),
    ("", "cleared"),
    ("", "after clear"),
    ("", "after reset"),
  ])
}

///|
async test "live SSE delivers the final event after Early Hints" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(2000)
  let seen : Array[(String, String, String)] = []
  let (ended, cursor) = client.consume_sse_once(
    origin + "/hinted",
    max_bytes=8192,
    on_event=fn(event) {
      seen.push((event.kind, event.id, event.data))
      true
    },
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("hint-next"))
  assert_eq(seen, [("update", "hint-next", "ready after hints")])
}

///|
async test "live SSE deadline closes an open subscription after delivery" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(1000)
  let seen : Array[(String, String)] = []
  let timed_out = try {
    ignore(
      client.consume_sse_once(origin + "/idle", max_bytes=8192, on_event=fn(
        event,
      ) {
        seen.push((event.id, event.data))
        true
      }),
    )
    false
  } catch {
    ClientError::Timeout => true
    _ => false
  }
  assert_true(timed_out)
  assert_eq(seen, [("idle-next", "subscription ready")])
}

///|
async test "live SSE ignores heartbeat comments inside a multiline event" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(2000)
  let seen : Array[(String, String, String)] = []
  let (ended, cursor) = client.consume_sse_once(
    origin + "/heartbeat",
    max_bytes=8192,
    on_event=fn(event) {
      seen.push((event.kind, event.id, event.data))
      true
    },
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("shelf-7"))
  assert_eq(seen, [("message", "shelf-7", "green\ntea")])
}

///|
async test "live SSE consumes a fixed-length batch without peer EOF" {
  guard @env.get_env_var("SHANHAI_SSE_TEST_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(2000)
  defer client.close()
  let seen : Array[(String, String)] = []
  let (ended, cursor) = client.consume_sse_once(
    origin + "/fixed-batch",
    max_bytes=8192,
    last_event_id="saved",
    on_event=fn(event) {
      seen.push((event.id, event.data))
      true
    },
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("fixed-next"))
  assert_eq(seen, [("saved", "inherited batch"), ("fixed-next", "finite batch")])
}
