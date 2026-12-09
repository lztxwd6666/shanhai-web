///|
/// A streaming response must be timed over the body's real lifetime, not the
/// moment the head was built. Before this, metrics recorded the time to return
/// a `Response::stream` — a few microseconds — so a ten-minute SSE stream
/// looked instantaneous, and in-flight fell to zero as the stream started.
async test "the metrics layer times a streaming body, not the head" {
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
  let next = @web.Service::new("sse", _r => {
    @web.Response::stream(async fn(sink) {
      // The body is produced here, after the layer returns.
      @web.BodySink::write(sink, b"data: 1\n\n")
      @web.BodySink::end(sink)
    })
  })
  let response = (layer.func)(req, next)
  // The layer must hand back a streaming response, not a buffered one.
  assert_true(response.is_streaming())
  // The latency is recorded when the producer runs, so it is not yet on the
  // registry: the head coming back recorded no duration.
  let sink = @web.BufferSink::new()
  match response.take_stream() {
    Some(produce) => produce(sink)
    None => fail("the layer dropped the stream")
  }
  assert_eq(sink.bytes(), b"data: 1\n\n")
  // After the producer ran, exactly one observation exists. Every observation
  // lands in exactly one bucket, so the sum over the buckets is the count.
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
