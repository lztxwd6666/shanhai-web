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

///|
/// A stream that declares its length lets the driver frame the body with
/// `Content-Length` instead of a chunked coding, and lets a `HEAD` report the
/// length of the body a `GET` would return.
async test "a sized stream declares its length" {
  let res = Response::stream(
    async fn(sink) {
      @web.BodySink::write(sink, b"hello")
      @web.BodySink::end(sink)
    },
    length=5L,
  )
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(5L))
}

///|
/// Without a declared length the driver knows nothing about the body size, so
/// the length stays unknown.
async test "an unsized stream declares no length" {
  let res = Response::stream(async fn(sink) { @web.BodySink::end(sink) })
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), None)
}

///|
/// A response that is not a stream has no streamed length, even though the
/// in-memory body does.
async test "a buffered response declares no stream length" {
  let res = Response::text("hello")
  assert_false(res.is_streaming())
  assert_eq(res.stream_length(), None)
  assert_eq(res.content_length(), Some(5L))
}

///|
/// `status` rebuilds the inner response but keeps the producer and its
/// declared length: a `206` with a known size is still a sized stream.
async test "status keeps the stream and its declared length" {
  let res = Response::stream(
    async fn(sink) {
      @web.BodySink::write(sink, b"hello")
      @web.BodySink::end(sink)
    },
    length=5L,
  ).status(206)
  assert_eq(res.inner().status().code, 206)
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(5L))
  let sink = BufferSink::new()
  match res.take_stream() {
    Some(produce) => {
      produce(sink)
      assert_eq(sink.bytes(), b"hello")
    }
    None => fail("no producer")
  }
}
