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
