///|
async fn cancel_event_send(task : @async.Task[SendOutcome]) -> Unit {
  task.cancel()
  let cancelled = try {
    ignore(task.wait())
    false
  } catch {
    @async.WaitedTaskAlreadyCancelled => true
    err => raise err
  }
  assert_true(cancelled)
}

///|
async test "an interrupted application event cannot end the response successfully" {
  for interval in [0, 15_000] {
    let sink = GatedHeartbeatSink::new()
    let mut later = None
    let res = response(
      stream => {
        @async.with_task_group(group => {
          let pending = group.spawn(
            () => stream.try_send(Event::new(data="first")),
            allow_failure=true,
          )
          sink.started.acquire()
          cancel_event_send(pending)
        })
        // A later write would be able to finish if the stream accepted it.
        sink.release.release()
        later = Some(stream.try_send(Event::new(data="later")))
      },
      heartbeat_interval_ms=interval,
    )
    guard res.take_stream() is Some(produce) else { fail("not a stream") }
    let failed = try {
      @async.with_timeout(1_000, () => produce(sink))
      false
    } catch {
      Failure(message) => message == "SSE event write interrupted"
      err => raise err
    }
    assert_true(
      failed,
      msg="partial application event was reported as complete",
    )
    assert_eq(later, Some(Disconnected))
    assert_eq(sink.written.to_bytes(), b"d")
    assert_eq(sink.ends, 0)
  }
}

///|
async test "cancelling a queued application send does not interrupt the stream" {
  let sink = GatedHeartbeatSink::new()
  let queued = @async.Semaphore::Semaphore(1, initial_value=0)
  let res = response(
    stream => {
      @async.with_task_group(group => {
        let first = group.spawn(() => stream.try_send(Event::new(data="first")))
        sink.started.acquire()
        let waiting = group.spawn(
          () => {
            queued.release()
            stream.try_send(Event::new(data="later"))
          },
          allow_failure=true,
        )
        queued.acquire()
        cancel_event_send(waiting)
        sink.release.release()
        assert_eq(first.wait(), Sent)
      })
    },
    heartbeat_interval_ms=0,
  )
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  @async.with_timeout(1_000, () => produce(sink))
  assert_eq(sink.written.to_bytes(), b"data: first\n\n")
  assert_eq(sink.ends, 1)
}
