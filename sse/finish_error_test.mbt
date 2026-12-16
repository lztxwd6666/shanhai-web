///|
struct ProgressSink {
  chunks : Array[Bytes]
  mut ends : Int32
}

///|
pub impl @web.BodySink for ProgressSink with fn write(self, data) {
  self.chunks.push(data)
}

///|
pub impl @web.BodySink for ProgressSink with fn end(self) {
  self.ends += 1
  raise Failure("fixture could not finish")
}

///|
async fn assert_failed_finish(heartbeat_interval_ms : Int32) -> Unit {
  let sink : ProgressSink = { chunks: [], ends: 0, }
  let mut cleaned = false
  let res = response(
    async fn(stream) {
      assert_eq(stream.try_send(Event::new(data="progress")), Sent)
      try stream.finish() catch {
        Failure(message) => assert_eq(message, "fixture could not finish")
        err => raise err
      } noraise {
        _ => fail("the in-memory sink must fail")
      }
      stream.finish()
      assert_eq(stream.try_send(Event::new(data="later")), Disconnected)
      if heartbeat_interval_ms > 0 {
        // Let the existing heartbeat scheduler observe the terminal state.
        @async.sleep(50)
      }
      cleaned = true
    },
    heartbeat_interval_ms~,
  )
  guard res.take_stream() is Some(produce) else { fail("expected a producer") }
  let ended_with_error = try {
    @async.with_timeout(1000, () => produce(sink))
    None
  } catch {
    Failure(message) => Some(message)
    err => raise err
  }
  assert_true(cleaned)
  assert_eq(sink.chunks, [b"data: progress\n\n"])
  assert_eq(sink.ends, 1)
  assert_eq(ended_with_error, Some("SSE stream finish failed"))
}

///|
async test "a failed SSE finish stays failed after cleanup" {
  assert_failed_finish(0)
}

///|
async test "a failed SSE finish stops heartbeats without interrupting cleanup" {
  assert_failed_finish(1)
}
