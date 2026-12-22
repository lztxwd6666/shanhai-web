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

///|
async test "live verified HTTPS SSE batches require application checkpoint confirmation" {
  guard @env.get_env_var("SHANHAI_SSE_TLS_ORIGIN") is Some(origin) &&
    @env.get_env_var("SHANHAI_SSE_TLS_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(2000)
  defer client.close()
  let seen : Array[(String, String)] = []
  let checkpoints : Array[String] = []
  let result = client.consume_sse_batches(
    origin + "/batch-series",
    max_bytes=8192,
    max_responses=2,
    total_timeout_ms=5000,
    on_event=event => {
      seen.push((event.id, event.data))
      true
    },
    confirm_checkpoint=cursor => {
      checkpoints.push(cursor)
      ConfirmAndContinue
    },
  )
  assert_eq(result.responses, 2)
  assert_eq(result.reason, ResponseLimit)
  assert_eq(result.cursor, Some("checkpoint-2"))
  assert_eq(checkpoints, ["checkpoint-1", "checkpoint-2"])
  assert_eq(seen, [
    ("checkpoint-1", "first batch"),
    ("checkpoint-2", "second batch"),
  ])
  let uncheckpointed : Array[String] = []
  let no_progress = client.consume_sse_batches(
    origin + "/batch-no-progress",
    max_bytes=8192,
    max_responses=2,
    total_timeout_ms=5000,
    last_event_id="saved",
    on_event=event => {
      assert_eq(event.id, "saved")
      uncheckpointed.push(event.data)
      true
    },
    confirm_checkpoint=_ => {
      fail("inherited ID must not become a new checkpoint")
    },
  )
  assert_eq(uncheckpointed, ["data only"])
  assert_eq(no_progress.responses, 1)
  assert_eq(no_progress.cursor, Some("saved"))
  assert_eq(no_progress.reason, NoProgress)
  let declined = client.consume_sse_batches(
    origin + "/batch-decline",
    max_bytes=8192,
    max_responses=2,
    total_timeout_ms=5000,
    on_event=event => {
      assert_eq(event.data, "requires confirmation")
      true
    },
    confirm_checkpoint=cursor => {
      assert_eq(cursor, "declined-next")
      DeclineCheckpoint
    },
  )
  assert_eq(declined.responses, 1)
  assert_eq(declined.cursor, None)
  assert_eq(declined.reason, CheckpointDeclined)
  let confirmed_stop = client.consume_sse_batches(
    origin + "/batch-stop",
    max_bytes=8192,
    max_responses=2,
    total_timeout_ms=5000,
    on_event=event => {
      assert_eq(event.data, "last requested batch")
      true
    },
    confirm_checkpoint=cursor => {
      assert_eq(cursor, "stop-next")
      ConfirmAndStop
    },
  )
  assert_eq(confirmed_stop.responses, 1)
  assert_eq(confirmed_stop.cursor, Some("stop-next"))
  assert_eq(confirmed_stop.reason, ConfirmedStop)
}
