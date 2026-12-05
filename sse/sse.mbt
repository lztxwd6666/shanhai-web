///|
/// A Server-Sent Event (WHATWG event-stream format).
///
/// SSE is a line-oriented framing: fields separated by `\n`, events separated
/// by a blank line. It matters that the server sends each event as its own
/// chunk — a client dispatches an event when it reads the blank line, so a
/// single buffered body would deliver everything at once.
pub struct Event {
  /// `event:` name; `None` means "message" per the spec.
  kind : String?
  /// `data:` payload. Multi-line data is split on newlines.
  data : String
  /// `id:` value; the client replays it as `Last-Event-ID`.
  id : String?
  /// `retry:` reconnection delay in milliseconds.
  retry : Int32?
  /// `:` comment line (used as a keep-alive).
  comment : String?
}

///|
pub fn Event::new(
  data~ : String,
  kind? : String,
  id? : String,
  retry? : Int32,
  comment? : String,
) -> Event {
  { kind, data, id, retry, comment, }
}

///|
/// Serialize the event as the bytes a server writes.
pub fn Event::encode(self : Event) -> String {
  let out = @buffer.Buffer()
  match self.comment {
    Some(c) => {
      out.write_string_utf8(": ")
      out.write_string_utf8(c)
      out.write_string_utf8("\n")
    }
    None => ()
  }
  match self.id {
    Some(id) => {
      out.write_string_utf8("id: ")
      out.write_string_utf8(id)
      out.write_string_utf8("\n")
    }
    None => ()
  }
  match self.kind {
    Some(kind) => {
      out.write_string_utf8("event: ")
      out.write_string_utf8(kind)
      out.write_string_utf8("\n")
    }
    None => ()
  }
  match self.retry {
    Some(ms) => {
      out.write_string_utf8("retry: ")
      out.write_string_utf8(ms.to_string())
      out.write_string_utf8("\n")
    }
    None => ()
  }
  // A comment-only event carries no data lines (SSE keep-alives).
  if self.data.length() > 0 || self.comment is None {
    for line in self.data.split("\n") {
      out.write_string_utf8("data: ")
      out.write_string_utf8(line)
      out.write_string_utf8("\n")
    }
  }
  out.write_string_utf8("\n")
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// A keep-alive comment event (`: ping`).
pub fn Event::ping(comment~ : String = "ping") -> Event {
  { kind: None, data: "", id: None, retry: None, comment: Some(comment), }
}

///|
/// The response headers an SSE stream requires.
pub fn headers() -> @http.Headers {
  let h = @http.Headers::new()
  h.add("Content-Type", "text/event-stream")
  h.add("Cache-Control", "no-cache")
  h.add("Connection", "keep-alive")
  h.add("X-Accel-Buffering", "no")
  h
}

///|
/// An SSE writer over a response body.
///
/// The framework's plain response model is buffered; streaming needs the
/// server's chunked writer, so this type exists for drivers that can flush.
/// Its contract: `send` writes one complete event, `comment` writes a
/// keep-alive, and `finish` ends the stream.
pub struct Stream {
  sink : &@web.BodySink
}

///|
/// Build an SSE stream over a body sink.
pub fn Stream::new(sink : &@web.BodySink) -> Stream {
  { sink, }
}

///|
/// Send one event.
pub async fn Stream::send(self : Stream, event : Event) -> Unit {
  self.sink.write(@utf8.encode(event.encode()))
}

///|
/// Send a keep-alive comment.
pub async fn Stream::keep_alive(self : Stream) -> Unit {
  self.sink.write(@utf8.encode(Event::ping(comment="keep-alive").encode()))
}

///|
/// Finish the stream.
pub async fn Stream::finish(self : Stream) -> Unit {
  self.sink.end()
}

///|
test "event encoding" {
  let e = Event::new(data="hello", kind="message", id="1")
  assert_eq(e.encode(), "id: 1\nevent: message\ndata: hello\n\n")
}

///|
test "multi line data" {
  let e = Event::new(data="a\nb")
  assert_eq(e.encode(), "data: a\ndata: b\n\n")
}

///|
test "ping" {
  assert_eq(Event::ping(comment="tick").encode(), ": tick\n\n")
}

///|
test "headers" {
  let h = headers()
  assert_eq(h.get("content-type"), Some("text/event-stream"))
  assert_eq(h.get("cache-control"), Some("no-cache"))
}
