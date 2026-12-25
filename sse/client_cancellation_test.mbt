///|
async fn assert_consumer_task_cancelled(task : @async.Task[Unit]) -> Unit {
  task.cancel()
  let cancelled = try {
    task.wait()
    false
  } catch {
    @async.WaitedTaskAlreadyCancelled => true
    err => raise err
  }
  assert_true(cancelled)
}

///|
async fn assert_cancelled_event_stops(keep_reading : Bool) -> Unit {
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let received = []
  let mut cleaned = false
  let mut returned = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          ignore(
            consume_client_events_with_cursor(
              read=_ => Some(b"id: 1\ndata: first\n\nid: 2\ndata: second\n\n"),
              on_event=event => {
                received.push(event.data)
                if received.length() == 1 {
                  started.release()
                  if @async.handle_cancellation(() => parked.acquire()) is None {
                    cleaned = true
                  }
                  keep_reading
                } else {
                  true
                }
              },
              max_bytes=128,
            ),
          )
          returned = true
        },
        allow_failure=true,
      )
      started.acquire()
      assert_consumer_task_cancelled(task)
    })
  })
  assert_true(cleaned)
  assert_false(returned)
  assert_eq(received, ["first"])
}

///|
async test "cancelled SSE event callback cannot dispatch another coalesced event" {
  assert_cancelled_event_stops(true)
}

///|
async test "cancelled SSE event callback cannot publish a normal consumer stop" {
  assert_cancelled_event_stops(false)
}

///|
async fn assert_cancelled_read_is_not_complete(eof : Bool) -> Unit {
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let received = []
  let hints = []
  let mut reads = 0
  let mut cleaned = false
  let mut returned = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          ignore(
            consume_client_events_with_cursor(
              read=_ => {
                reads += 1
                if reads == 1 {
                  Some(b"retry: 25\nid: next\ndata: ready\n\n")
                } else {
                  started.release()
                  if @async.handle_cancellation(() => parked.acquire()) is None {
                    cleaned = true
                  }
                  if eof {
                    None
                  } else {
                    Some(b"data: later\n\n")
                  }
                }
              },
              on_event=event => {
                received.push(event.data)
                true
              },
              on_retry_ms=hint => hints.push(hint),
              max_bytes=128,
            ),
          )
          returned = true
        },
        allow_failure=true,
      )
      started.acquire()
      assert_consumer_task_cancelled(task)
    })
  })
  assert_true(cleaned)
  assert_false(returned)
  assert_eq(received, ["ready"])
  assert_eq(hints, [])
  assert_eq(reads, 2)
}

///|
async test "cancelled SSE reader cannot publish EOF cursor or retry hint" {
  assert_cancelled_read_is_not_complete(true)
}

///|
async test "cancelled SSE reader cannot deliver a returned chunk" {
  assert_cancelled_read_is_not_complete(false)
}

///|
suberror FixtureConsumerDeadline

///|
async test "SSE callback cleanup cannot turn its deadline into a successful stop" {
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let expired = try {
    ignore(
      @async.with_timeout(
        100,
        () => {
          consume_client_events(
            read=_ => Some(b"data: ready\n\n"),
            on_event=_ => {
              if @async.handle_cancellation(() => parked.acquire()) is None {
                cleaned = true
              }
              false
            },
            max_bytes=128,
          )
        },
        error=FixtureConsumerDeadline,
      ),
    )
    false
  } catch {
    FixtureConsumerDeadline => true
    err => raise err
  }
  assert_true(cleaned)
  assert_true(expired)
}

///|
async test "zero-byte SSE budget does not invoke reader or event callbacks" {
  let (end, cursor) = consume_client_events_with_cursor(
    read=_ => fail("zero budget must not read"),
    on_event=_ => fail("zero budget must not dispatch"),
    max_bytes=0,
  )
  assert_true(end is ByteLimitReached)
  assert_eq(cursor, None)
}

///|
async test "already-cancelled zero-byte SSE call cannot publish normal completion" {
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut returned = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          started.release()
          if @async.handle_cancellation(() => parked.acquire()) is None {
            cleaned = true
          }
          ignore(
            consume_client_events_with_cursor(
              read=_ => fail("zero budget must not read"),
              on_event=_ => fail("zero budget must not dispatch"),
              max_bytes=0,
            ),
          )
          returned = true
        },
        allow_failure=true,
      )
      started.acquire()
      assert_consumer_task_cancelled(task)
    })
  })
  assert_true(cleaned)
  assert_false(returned)
}
