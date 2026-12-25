///|
suberror FixtureSseWriteError {
  FailedWrite(Int32)
}

///|
/// A portable host sink may accept a prefix and then report an ordinary
/// failure. No network transport or cancellation is needed to test this.
struct FailedEventSink {
  out : @buffer.Buffer
  fail_on : Int32
  mut writes : Int32
  mut ends : Int32
}

///|
fn FailedEventSink::new(fail_on : Int32) -> FailedEventSink {
  { out: @buffer.Buffer(), fail_on, writes: 0, ends: 0, }
}

///|
pub impl @web.BodySink for FailedEventSink with fn write(self, data) {
  self.writes += 1
  if self.writes == self.fail_on {
    self.out.write_bytesview(data[:1])
    raise FixtureSseWriteError::FailedWrite(self.writes)
  }
  self.out.write_bytesview(data)
}

///|
pub impl @web.BodySink for FailedEventSink with fn end(self) {
  self.ends += 1
}

///|
async test "failed SSE event propagates the sink's typed error after cleanup" {
  for interval in [0, 15_000] {
    let sink = FailedEventSink::new(2)
    let mut cleaned = false
    let res = response(
      async fn(stream) {
        assert_eq(stream.try_send(Event::new(data="first")), Sent)
        assert_eq(stream.try_send(Event::new(data="second")), Disconnected)
        assert_eq(stream.try_send(Event::new(data="later")), Disconnected)
        stream.finish()
        cleaned = true
      },
      heartbeat_interval_ms=interval,
    )
    guard res.take_stream() is Some(produce) else { fail("expected SSE") }
    let result = try {
      @async.with_timeout(1000, () => produce(sink))
      None
    } catch {
      FixtureSseWriteError::FailedWrite(n) => Some(n)
      err => raise err
    }
    assert_true(cleaned)
    assert_eq(result, Some(2))
    assert_eq(sink.out.to_bytes(), b"data: first\n\nd")
    assert_eq(sink.writes, 2)
    assert_eq(sink.ends, 0)
  }
}

///|
async test "failed SSE heartbeat propagates its typed error after producer cleanup" {
  let sink = FailedEventSink::new(1)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let res = response(
    async fn(_stream) {
      defer {
        cleaned = true
      }
      parked.acquire()
    },
    heartbeat_interval_ms=1,
  )
  guard res.take_stream() is Some(produce) else { fail("expected SSE") }
  let result = try {
    @async.with_timeout(1000, () => produce(sink))
    None
  } catch {
    FixtureSseWriteError::FailedWrite(n) => Some(n)
    err => raise err
  }
  assert_true(cleaned)
  assert_eq(result, Some(1))
  assert_eq(sink.out.to_bytes(), b":")
  assert_eq(sink.writes, 1)
  assert_eq(sink.ends, 0)
}

///|
async test "finished SSE response stays successful after a later Disconnected outcome" {
  let sink = @web.BufferSink::new()
  let res = response(
    async fn(stream) {
      assert_eq(stream.try_send(Event::new(data="done")), Sent)
      stream.finish()
      assert_eq(stream.try_send(Event::new(data="later")), Disconnected)
    },
    heartbeat_interval_ms=0,
  )
  guard res.take_stream() is Some(produce) else { fail("expected SSE") }
  produce(sink)
  assert_eq(sink.bytes(), b"data: done\n\n")
  assert_true(sink.is_ended())
}

///|
async test "TestKit preserves its typed SSE capture limit after producer cleanup" {
  let mut cleaned = false
  let app = @web.App::new().try_get("/events", _ => {
    response(
      async fn(stream) {
        assert_eq(stream.try_send(Event::new(data="first")), Sent)
        ignore(stream.try_send(Event::new(data="second")))
        cleaned = true
      },
      heartbeat_interval_ms=0,
    )
  })
  let request = @testkit.TestRequest::new(@http.Get, "/events")
  let result = Ok(request.send(app, max_response_bytes=13)) catch {
    err => Err(err)
  }
  assert_true(cleaned)
  guard result is Err(@testkit.TestError::ResponseTooLarge(13)) else {
    fail("expected the original typed capture limit")
  }
  let complete = request.send(app, max_response_bytes=64)
  assert_eq(complete.body(), b"data: first\n\ndata: second\n\n")
}
