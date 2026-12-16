///|
/// Wire-format and stream-contract tests. A client parses the bytes, so the
/// encoding tests assert on the exact serialized event, not on a struct.

///|
/// A sink that records every `write` as its own chunk, so a test can prove a
/// stream produces one chunk per event and preserves order.
struct ChunkSink {
  chunks : Array[Bytes]
  mut ended : Bool
}

///|
fn ChunkSink::new() -> ChunkSink {
  { chunks: [], ended: false, }
}

///|
pub impl @web.BodySink for ChunkSink with fn write(self, data) {
  self.chunks.push(data)
}

///|
pub impl @web.BodySink for ChunkSink with fn end(self) {
  self.ended = true
}

///|
/// A sink whose writes fail, modelling a peer that closed the connection. The
/// server's chunked sink propagates a transport error the same way: it raises
/// from inside `BodySink::write`.
struct ClosedSink {}

///|
fn ClosedSink::new() -> ClosedSink {
  ClosedSink::{ }
}

///|
pub impl @web.BodySink for ClosedSink with fn write(_self, _data) {
  raise Failure("peer closed")
}

///|
pub impl @web.BodySink for ClosedSink with fn end(_self) {
  raise Failure("peer closed")
}

///|
fn request_with(headers : @http.Headers) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/events",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
test "comment-only event has no data line" {
  assert_eq(Event::ping().encode(), ": ping\n\n")
  // An empty payload plus a comment is still comment-only: keep-alives must
  // not dispatch an event.
  assert_eq(Event::new(data="", comment="tick").encode(), ": tick\n\n")
}

///|
test "comment-only events fold each line break once" {
  for comment in ["service\r\nready", "service\nready", "service\rready"] {
    assert_eq(Event::ping(comment~).encode(), ": service ready\n\n")
  }
  assert_eq(
    Event::ping(comment="service\r\n\nready").encode(),
    ": service  ready\n\n",
  )
}

///|
async test "a comment does not suppress a typed event with empty data" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  stream.send(Event::new(data="", kind="done", comment="finished"))
  assert_eq(sink.chunks, [b": finished\nevent: done\ndata: \n\n"])
}

///|
test "a comment with only resume and retry fields stays silent" {
  assert_eq(
    Event::new(data="", comment="idle", id="7", retry=500).encode(),
    ": idle\nid: 7\nretry: 500\n\n",
  )
}

///|
test "control blocks encode only supplied reconnect metadata" {
  assert_eq(Event::control(retry=2500).encode(), "retry: 2500\n\n")
  assert_eq(Event::control(id="").encode(), "id: \n\n")
  assert_eq(
    Event::control(id="更新-7", retry=0).encode(),
    "id: 更新-7\nretry: 0\n\n",
  )
  assert_eq(Event::control().encode(), "\n")
}

///|
async test "control blocks stay in order with application events" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  assert_eq(stream.try_send(Event::control(retry=2500)), Sent)
  assert_eq(stream.try_send(Event::new(data="first", id="7")), Sent)
  assert_eq(stream.try_send(Event::control(id="")), Sent)
  assert_eq(stream.try_send(Event::new(data="")), Sent)
  assert_eq(sink.chunks, [
    b"retry: 2500\n\n", b"id: 7\ndata: first\n\n", b"id: \n\n", b"data: \n\n",
  ])
}

///|
test "data with no trailing newline is one data line" {
  assert_eq(Event::new(data="hello").encode(), "data: hello\n\n")
}

///|
test "empty data is one empty data line" {
  // The client appends LF per `data:` line, then strips one trailing LF, so
  // this dispatches an event whose data is empty.
  assert_eq(Event::new(data="").encode(), "data: \n\n")
}

///|
test "a trailing newline in data keeps a final empty line" {
  // Without the second line the client would strip the trailing LF and lose
  // the newline the payload ended with.
  assert_eq(Event::new(data="a\n").encode(), "data: a\ndata: \n\n")
}

///|
test "multiple data lines" {
  assert_eq(
    Event::new(data="one\ntwo\nthree").encode(),
    "data: one\ndata: two\ndata: three\n\n",
  )
}

///|
test "retry is a decimal millisecond field" {
  assert_eq(
    Event::new(data="x", retry=1500).encode(),
    "retry: 1500\ndata: x\n\n",
  )
  assert_eq(
    Event::new(data="x", id="7", kind="tick", retry=0).encode(),
    "id: 7\nevent: tick\nretry: 0\ndata: x\n\n",
  )
}

///|
test "a negative retry is omitted" {
  // WHATWG: `retry` is valid only when the value is all ASCII digits. A
  // negative number is not, so the field is ignored, not emitted.
  assert_eq(Event::new(data="x", retry=-1).encode(), "data: x\n\n")
  assert_eq(Event::new(data="x", retry=-1000).encode(), "data: x\n\n")
}

///|
async test "each send is exactly one ordered chunk" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  let first = Event::new(data="one", id="1")
  let second = Event::new(data="two\nlines", kind="tick")
  assert_true(stream.try_send(first) is Sent)
  assert_true(stream.try_send(second) is Sent)
  assert_eq(sink.chunks.length(), 2)
  assert_eq(@utf8.decode_lossy(sink.chunks[0]), "id: 1\ndata: one\n\n")
  assert_eq(
    @utf8.decode_lossy(sink.chunks[1]),
    "event: tick\ndata: two\ndata: lines\n\n",
  )
}

///|
async test "a buffered sink receives the concatenated events byte-for-byte" {
  let sink = @web.BufferSink::new()
  let stream = Stream::new(sink)
  let first = Event::new(data="one", id="1")
  let second = Event::new(data="two", kind="tick")
  let third = Event::ping(comment="tick")
  assert_true(stream.try_send(first) is Sent)
  assert_true(stream.try_send(second) is Sent)
  assert_true(stream.try_send(third) is Sent)
  assert_eq(
    sink.bytes(),
    @utf8.encode(first.encode() + second.encode() + third.encode()),
  )
}

///|
async test "send reports Sent for a healthy sink" {
  let sink = @web.BufferSink::new()
  let stream = Stream::new(sink)
  assert_true(stream.try_send(Event::new(data="hi")) is Sent)
}

///|
async test "send reports Disconnected when the sink raises" {
  // A peer that went away surfaces as a raised transport error inside
  // `BodySink::write`; the stream turns that into a value the handler can
  // branch on instead of an error that unwinds the whole producer.
  let stream = Stream::new(ClosedSink::new())
  assert_true(stream.try_send(Event::new(data="hi")) is Disconnected)
}

///|
async test "keep_alive writes one comment event and reports Sent" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  assert_true(stream.try_keep_alive() is Sent)
  assert_eq(sink.chunks.length(), 1)
  assert_eq(@utf8.decode_lossy(sink.chunks[0]), ": keep-alive\n\n")
}

///|
async test "keep_alive reports Disconnected when the sink raises" {
  let stream = Stream::new(ClosedSink::new())
  assert_true(stream.try_keep_alive() is Disconnected)
}

///|
async test "finish ends the sink" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  stream.finish()
  assert_true(sink.ended)
}

///|
test "last_event_id reads the reconnection header" {
  let exact = @http.Headers::new()
  exact.add("Last-Event-ID", "42")
  assert_eq(last_event_id(request_with(exact)), Some("42"))
  // Header names are case-insensitive.
  let lower = @http.Headers::new()
  lower.add("last-event-id", "abc")
  assert_eq(last_event_id(request_with(lower)), Some("abc"))
}

///|
test "last_event_id is None without the header" {
  let headers = @http.Headers::new()
  assert_eq(last_event_id(request_with(headers)), None)
}

///|
test "last_event_id treats an empty header as absent" {
  // WHATWG only sets the header for a non-empty stored id, so an empty value
  // carries no resume point.
  let headers = @http.Headers::new()
  headers.add("Last-Event-ID", "")
  assert_eq(last_event_id(request_with(headers)), None)
}

///|
test "NUL excludes the id field only; an empty id resets the resume point" {
  assert_eq(
    Event::new(data="a\u{00}b", id="x\u{00}y").encode(),
    "data: a\u{00}b\n\n",
  )
  assert_eq(Event::new(data="reset", id="").encode(), "id: \ndata: reset\n\n")
}

///|
async test "no event or heartbeat is sent after finish" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  stream.finish()
  stream.finish()
  assert_eq(stream.try_send(Event::new(data="late")), Disconnected)
  assert_eq(stream.try_keep_alive(), Disconnected)
  assert_true(sink.chunks.is_empty())
}

///|
async test "producer failure is not mistaken for a clean event-stream end" {
  for interval in [0, 15_000] {
    let stream = Stream::new(ChunkSink::new())
    let failed = try {
      stream.run(
        _s => raise Failure("source closed"),
        heartbeat_interval_ms=interval,
      )
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
async test "response streams only events after the browser resume point" {
  let app = @web.App::new().get("/events", req => {
    let from = last_event_id(req)
    response(
      async fn(stream) {
        if from is None {
          stream.send(Event::new(data="one", id="1"))
        }
        stream.send(Event::new(data="two", id="2"))
      },
      heartbeat_interval_ms=0,
    )
  })
  let h = @http.Headers::new()
  h.add("Last-Event-ID", "1")
  let res = app.handle(request_with(h))
  assert_eq(
    res.inner().headers().get("content-type"),
    Some("text/event-stream"),
  )
  assert_eq(res.inner().headers().get("cache-control"), Some("no-cache"))
  assert_eq(res.inner().headers().get("x-accel-buffering"), Some("no"))
  assert_eq(res.inner().headers().get("connection"), None)
  assert_eq(res.stream_length(), None)
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  let sink = ChunkSink::new()
  produce(sink)
  assert_eq(sink.chunks, [b"id: 2\ndata: two\n\n"])
  assert_true(sink.ended)
}

///|
async test "a multiline report is one exact sink write" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  let row = "Café 🚀\r\n\r東京\n"
  let framed = "data: Café 🚀\ndata: \ndata: 東京\n"
  let event = Event::new(data=row.repeat(512), id="42", kind="report")
  let expected = "id: 42\nevent: report\n" + framed.repeat(512) + "data: \n\n"
  assert_eq(event.encode(), expected)
  assert_true(stream.try_send(event) is Sent)
  assert_eq(sink.chunks.length(), 1)
  assert_eq(sink.chunks[0], @utf8.encode(expected))
}

///|
test "rendering data lines retains lossy decoding of unpaired UTF-16" {
  let unit = (0xD800).unsafe_to_char()
  let data = String::from_array(['x', unit, '\r', '\n', unit, 'y', '\r'])
  let event = Event::new(data~)
  assert_eq(event.encode(), "data: x���\ndata: ���y\ndata: \n\n")
}
