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

///|
async test "live SSE batch reset only clears with caller consent and stops" {
  guard @env.get_env_var("SHANHAI_SSE_TLS_ORIGIN") is Some(origin) &&
    @env.get_env_var("SHANHAI_SSE_TLS_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(2000)
  defer client.close()
  let mut durable : String? = Some("saved")
  for decision in [None, Some(false), Some(true)] {
    let mut reset_calls = 0
    let result = client.consume_sse_batches(
      origin + "/batch-reset",
      max_bytes=8192,
      max_responses=2,
      total_timeout_ms=5000,
      last_event_id?=durable,
      on_event=event => {
        assert_eq(event.id, "saved")
        assert_eq(event.data, "closing this batch")
        true
      },
      confirm_checkpoint=_ => fail("empty ID is not a nonempty checkpoint"),
      confirm_reset?=decision.map(accept => {
        fn() {
          reset_calls += 1
          if accept {
            durable = None
          }
          accept
        }
      }),
    )
    assert_eq(result.responses, 1)
    assert_eq(result.cursor, durable)
    match decision {
      None => {
        assert_eq(reset_calls, 0)
        assert_eq(result.reason, NoProgress)
      }
      Some(false) => {
        assert_eq(reset_calls, 1)
        assert_eq(result.reason, CheckpointDeclined)
      }
      Some(true) => {
        assert_eq(reset_calls, 1)
        assert_eq(result.reason, ConfirmedStop)
      }
    }
  }
  assert_eq(durable, None)
  let (ended, cursor) = client.consume_sse(
    origin + "/batch-reset",
    max_bytes=8192,
    last_event_id?=durable,
    on_event=event => {
      assert_eq(event.data, "new start")
      true
    },
  )
  assert_true(ended is @sse.EndOfInput)
  assert_eq(cursor, Some("fresh"))
}

///|
async test "verified SSE batches stop on an explicit bodyless 204" {
  guard @env.get_env_var("SHANHAI_SSE_TLS_ORIGIN") is Some(origin) &&
    @env.get_env_var("SHANHAI_SSE_TLS_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(2000)
  defer client.close()
  let events = Ref(0)
  let checkpoints = Ref(0)
  let result = client.consume_sse_batches(
    origin + "/batch-terminal",
    max_bytes=512,
    max_responses=4,
    total_timeout_ms=5000,
    on_event=_ => {
      events.val += 1
      true
    },
    confirm_checkpoint=cursor => {
      assert_eq(cursor, "terminal-1")
      checkpoints.val += 1
      ConfirmAndContinue
    },
  )
  assert_eq(result.responses, 2)
  assert_eq(result.cursor, Some("terminal-1"))
  assert_true(result.reason is NoProgress)
  assert_eq(events.val, 1)
  assert_eq(checkpoints.val, 1)
}

///|
async test "verified HTTPS SSE accepts a close-delimited report with authenticated TLS EOF" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  defer control.close()
  let events : Array[(String, String)] = []
  let url = origin + "/sse-close"
  let (end, cursor) = client.consume_sse(url, max_bytes=8192, on_event=event => {
    events.push((event.id, event.data))
    if events.length() == 1 {
      assert_eq(events, [("edition-1", "first report")])
      let receipt = control.send(
        Request::new(verb="GET", url=origin + "/sse-close-observed"),
      )
      assert_eq(receipt.status, 200)
      assert_eq(receipt.body, b"first SSE event observed")
    }
    true
  })
  assert_true(end is @sse.EndOfInput)
  assert_eq(cursor, Some("edition-2"))
  assert_eq(events, [
    ("edition-1", "first report"),
    ("edition-2", "second report"),
  ])
  let (resumed, resumed_cursor) = client.consume_sse(
    url,
    max_bytes=8192,
    last_event_id?=cursor,
    on_event=event => {
      events.push((event.id, event.data))
      true
    },
  )
  assert_true(resumed is @sse.EndOfInput)
  assert_eq(resumed_cursor, Some("edition-3"))
  assert_eq(events, [
    ("edition-1", "first report"),
    ("edition-2", "second report"),
    ("edition-3", "resumed report"),
  ])
  assert_eq(client.pool_size(), 0)
  println(
    "verified HTTPS/1.1 SSE: early event, authenticated TLS close, exact cursor resume",
  )
}
