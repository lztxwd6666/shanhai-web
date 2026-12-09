///|
/// A streaming response keeps the in-flight gauge at 1 and records no duration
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
