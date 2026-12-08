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
/// Split a field value on any SSE line terminator (CRLF, LF, or CR).
///
/// The event-stream parser treats all three as a line end, so a raw one carried
/// into `data:`, `event:`, or `id:` would inject a new field. Splitting on all
/// three keeps the value inside the field it belongs to.
fn split_lines(text : StringView) -> Array[String] {
  let out = []
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    match text.code_unit_at(i) {
      0x0A => {
        out.push(text[start:i].to_owned())
        i = i + 1
        start = i
      }
      0x0D => {
        out.push(text[start:i].to_owned())
        i = i + 1
        // Consume an LF that completes a CRLF.
        if i < text.length() && text.code_unit_at(i) == 0x0A {
          i = i + 1
        }
        start = i
      }
      _ => i = i + 1
    }
  }
  out.push(text[start:].to_owned())
  out
}

///|
/// Serialize the event as the bytes a server writes.
pub fn Event::encode(self : Event) -> String {
  let out = @buffer.Buffer()
  match self.comment {
    Some(c) => {
      out.write_string_utf8(": ")
      // A comment is a single line; fold any embedded line break into a space.
      out.write_string_utf8(fold_line(c))
      out.write_string_utf8("\n")
    }
    None => ()
  }
  match self.id {
    Some(id) => {
      out.write_string_utf8("id: ")
      out.write_string_utf8(fold_line(id))
      out.write_string_utf8("\n")
    }
    None => ()
  }
  match self.kind {
    Some(kind) => {
      out.write_string_utf8("event: ")
      out.write_string_utf8(fold_line(kind))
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
    for line in split_lines(self.data) {
      out.write_string_utf8("data: ")
      out.write_string_utf8(line)
      out.write_string_utf8("\n")
    }
  }
  out.write_string_utf8("\n")
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Replace any CR/LF in a single-line field with a space so it cannot inject a
/// new field.
fn fold_line(value : StringView) -> String {
  let out = @buffer.Buffer()
  for c in value {
    match c {
      '\r' | '\n' => out.write_string_utf8(" ")
      _ => out.write_char_utf8(c)
    }
  }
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
