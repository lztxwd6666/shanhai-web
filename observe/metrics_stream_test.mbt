///|
/// A running producer keeps the in-flight gauge at 1 and records no duration
/// until the producer has finished. Both were measured at the head before: a
/// ten-minute SSE stream looked instantaneous, and in-flight fell to zero the
/// moment the stream started.
async test "the metrics layer follows a streaming body, not its head" {
  let registry = Registry::new()
  let layer = metrics(registry)
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/events",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let gauge_at_produce : Ref[Int64] = Ref(-1L)
  let next = @web.Service::new("sse", _r => {
    @web.Response::stream(async fn(sink) {
      // The producer runs after the layer returned. Read the gauge from here:
      // it must still be 1, not 0.
      gauge_at_produce.val = registry.gauge_value("shanhai_requests_in_flight")
      @web.BodySink::write(sink, b"data: 1\n\n")
      @web.BodySink::end(sink)
    })
  })
  let response = (layer.func)(req, next)
  assert_true(response.is_streaming())
  // The head came back without recording anything.
  assert_true(
    registry.histogram("shanhai_request_duration_ms") is None,
    msg="a streaming head must not record a duration",
  )
  let sink = @web.BufferSink::new()
  match response.take_stream() {
    Some(produce) => produce(sink)
    None => fail("the layer dropped the stream")
  }
  assert_eq(sink.bytes(), b"data: 1\n\n")
  assert_true(
    gauge_at_produce.val == 1L,
    msg="in-flight must stay 1 while the body is being produced",
  )
  // After the producer finished: the gauge dropped and one duration recorded.
  assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
  match registry.histogram("shanhai_request_duration_ms") {
    Some(counts) => {
      let mut observed = 0
      for c in counts {
        observed = observed + c.to_int()
      }
      assert_eq(observed, 1)
    }
    None => fail("no duration was recorded after the stream finished")
  }
}

///|
fn metrics_req(verb : @http.Method) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb~,
      target="/stream",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
fn duration_count(registry : Registry) -> UInt64 {
  let mut total = 0UL
  for count in registry.histogram("shanhai_request_duration_ms").unwrap_or([]) {
    total = total + count
  }
  total
}

///|
async test "HEAD and bodyless responses finish their metrics at dispatch" {
  for
    (verb, code) in [
      (@http.Head, 200),
      (@http.Get, 100),
      (@http.Get, 204),
      (@http.Get, 205),
      (@http.Get, 304),
    ] {
    let registry = Registry::new()
    let ran = Ref(false)
    let app = @web.App::new()
      .wrap(metrics(registry))
      .get("/stream", _ => {
        @web.Response::stream(_ => ran.val = true, length=42L).status(code)
      })
    let response = app.handle(metrics_req(verb))
    assert_eq(response.inner().status().code, code)
    assert_eq(response.stream_length(), Some(42L))
    assert_false(ran.val)
    assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
    assert_eq(duration_count(registry), 1UL)
  }
}

///|
async test "an abandoned response head does not leave a phantom active producer" {
  let registry = Registry::new()
  let app = @web.App::new()
    .wrap(metrics(registry))
    .get("/stream", _ => @web.Response::stream(_ => ()))
  let response = app.handle(metrics_req(@http.Get))
  assert_true(response.is_streaming())
  assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
  // No stream completion was observed. Do not claim a latency sample for it.
  assert_eq(duration_count(registry), 0UL)
}

///|
async test "cancellation while dispatching balances the gauge and records one duration" {
  let registry = Registry::new()
  let entered : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  let hold : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  let app = @web.App::new()
    .wrap(metrics(registry))
    .get("/stream", _ => {
      entered.put(())
      hold.get()
      @web.Response::text("finished")
    })
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(() => app.handle(metrics_req(@http.Get)))
      entered.get()
      assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 1L)
      task.cancel()
    })
  })
  assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
  assert_eq(duration_count(registry), 1UL)
}

///|
async test "concurrent producers balance independently when one is cancelled" {
  let registry = Registry::new()
  let entered : @async.Queue[Unit] = @async.Queue(kind=Blocking(2))
  let hold : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  let app = @web.App::new()
    .wrap(metrics(registry))
    .get("/stream", _ => {
      @web.Response::stream(_ => {
        entered.put(())
        hold.get()
      })
    })
  let first = app.handle(metrics_req(@http.Get))
  let second = app.handle(metrics_req(@http.Get))
  guard first.take_stream() is Some(a) else { fail("expected stream") }
  guard second.take_stream() is Some(b) else { fail("expected stream") }
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let cancelled = group.spawn(() => a(@web.BufferSink::new()))
      let normal = group.spawn(() => b(@web.BufferSink::new()))
      entered.get()
      entered.get()
      assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 2L)
      cancelled.cancel()
      cancelled.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
      assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 1L)
      assert_eq(duration_count(registry), 1UL)
      hold.put(())
      normal.wait()
    })
  })
  assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
  assert_eq(duration_count(registry), 2UL)
}

///|
async test "failed producers preserve the error and record one duration" {
  let registry = Registry::new()
  let app = @web.App::new()
    .wrap(metrics(registry))
    .get("/stream", _ => {
      @web.Response::stream(_ => {
        raise @web.HttpError::Internal("producer stopped")
      })
    })
  let response = app.handle(metrics_req(@http.Get))
  guard response.take_stream() is Some(produce) else { fail("expected stream") }
  let failed = try {
    produce(@web.BufferSink::new())
    false
  } catch {
    @web.HttpError::Internal(message) => message == "producer stopped"
    _ => false
  }
  assert_true(failed)
  assert_eq(registry.gauge_value("shanhai_requests_in_flight"), 0L)
  assert_eq(duration_count(registry), 1UL)
}
