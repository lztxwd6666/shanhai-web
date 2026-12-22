///|
async test "live verified HTTPS SSE delivers and explicitly resumes one response" {
  guard @env.get_env_var("SHANHAI_SSE_TLS_ORIGIN") is Some(origin) &&
    @env.get_env_var("SHANHAI_SSE_TLS_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(2000)
  defer client.close()
  let stopped_events : Array[String] = []
  let (stopped, no_cursor) = client.consume_sse(
    origin + "/stop",
    max_bytes=8192,
    on_event=event => {
      stopped_events.push(event.data)
      false
    },
  )
  assert_true(stopped is @sse.StoppedByConsumer)
  assert_eq(no_cursor, None)
  assert_eq(stopped_events, ["ready while open"])
  let events : Array[(String, String)] = []
  let handler : async (@sse.ReceivedEvent) -> Bool = event => {
    events.push((event.id, event.data))
    true
  }
  let (ended, cursor) = client.consume_sse(
    origin + "/finite",
    max_bytes=8192,
    on_event=handler,
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("next"))
  let (resumed, next) = client.consume_sse(
    origin + "/finite",
    max_bytes=8192,
    last_event_id?=cursor,
    on_event=handler,
  )
  assert_true(resumed is @sse.EndOfInput)
  assert_eq(next, Some("after-next"))
  assert_eq(events, [
    ("next", "finite TLS batch"),
    ("next", "inherited"),
    ("after-next", "resumed TLS batch"),
  ])
}
