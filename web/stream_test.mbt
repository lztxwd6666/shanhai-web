///|
/// Streaming stays a `web` concept: the producer lives on `web.Response`, the
/// wire type `http.Response` stays free of function values, and the server reads
/// the producer directly.
async test "stream producer is reachable from the response" {
  let res = Response::stream(async fn(sink) {
    @web.BodySink::write(sink, b"x")
    @web.BodySink::end(sink)
  })
  assert_true(res.is_streaming())
  let sink = BufferSink::new()
  match res.take_stream() {
    Some(produce) => {
      produce(sink)
      assert_eq(sink.bytes(), b"x")
    }
    None => fail("no producer")
  }
}

///|
async test "buffer sink rejects nothing and records order" {
  let sink = BufferSink::new()
  @web.BodySink::write(sink, b"a")
  @web.BodySink::write(sink, b"b")
  @web.BodySink::end(sink)
  assert_eq(sink.bytes(), b"ab")
  assert_true(sink.is_ended())
}
