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
  /// `retry:` reconnection delay in milliseconds. A negative value is invalid
  /// per WHATWG (`retry` accepts ASCII digits only) and is omitted at encode
  /// time rather than clamped, so a caller cannot accidentally shorten the
  /// client's backoff with a value the client would ignore anyway.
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
    // WHATWG: "If the field value consists of only ASCII digits" — a negative
    // number is not digits-only, so the field is dropped. `0` is valid.
    Some(ms) if ms >= 0 => {
      out.write_string_utf8("retry: ")
      out.write_string_utf8(ms.to_string())
      out.write_string_utf8("\n")
    }
    _ => ()
  }
  // A comment-only event carries no data lines (SSE keep-alives). Anything
  // else gets at least one: the client appends an LF per `data:` line and then
  // strips one trailing LF, so `data: \n\n` is an event whose data is empty,
  // while no `data:` line at all means the event is not dispatched.
  if self.comment is None || self.data.length() > 0 {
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
/// The `Last-Event-ID` a reconnecting client sent, or `None`.
///
/// A browser `EventSource` resends the last `id:` it saw in this header when
/// it reconnects. A handler uses it to resume where the client left off:
/// replay the events after that id rather than starting over.
///
/// An empty header is treated as absent: the spec never sets the header for an
/// empty stored id, so an empty value carries no resume point.
pub fn last_event_id(req : @web.Request) -> String? {
  match req.header("Last-Event-ID") {
    Some(id) if id.length() > 0 => Some(id)
    _ => None
  }
}

///|
/// An SSE writer over a response body.
///
/// The framework's plain response model is buffered; streaming needs the
/// server's chunked writer, so this type exists for drivers that can flush.
/// Its contract: `send` writes one complete event as a single `write` call,
/// `keep_alive` writes a comment event, and `finish` ends the stream.
///
/// A `Stream` is shared: an application producer and the heartbeat run in
/// separate tasks over the same sink. `BodySink::write` may suspend mid-write,
/// so every write takes the internal lock; without it two events' bytes
/// interleave on the wire and the client parses a malformed event.
pub struct Stream {
  sink : &@web.BodySink
  write_lock : @async.Mutex
}

///|
/// Build an SSE stream over a body sink.
pub fn Stream::new(sink : &@web.BodySink) -> Stream {
  { sink, write_lock: @async.Mutex::Mutex(), }
}

///|
/// Whether a write reached the sink.
///
/// `BodySink::write` is declared without an error type in `web`, but an
/// implementation may still raise from inside it, and the value propagates
/// through the non-raising signature. The HTTP/1.x chunked and raw sinks do
/// exactly that when the transport write fails, so `Stream` catches it and
/// reports the result here. Without this a handler could not tell a delivered
/// event from a dropped one: the driver wraps the producer in
/// `catch { _ => () }`, so an escaping error would end the stream silently.
///
/// Caveat: the HTTP/2 and HTTP/3 sinks swallow transport errors internally, so
/// on those protocols `Disconnected` is not observable and `send` reports
/// `Sent` even after the peer is gone. Fixing that needs a change in `server`.
#derive(Eq, Debug)
pub(all) enum SendOutcome {
  /// The event was handed to the sink in one piece.
  Sent
  /// The sink raised; the peer is gone or the connection is unusable. Stop
  /// producing and return from the stream producer.
  Disconnected
}

///|
/// Send one event as a single write.
///
/// The 1.x contract: a handler that streams to a slow or vanished peer cannot
/// act on the failure, so this form keeps the `Unit` return it has always had.
/// A producer that wants to stop early calls `try_send` instead.
pub async fn Stream::send(self : Stream, event : Event) -> Unit {
  ignore(self.try_send(event))
}

///|
/// Send one event and report whether it reached the sink.
///
/// `BodySink::write` is declared without an error type in `web`, but the
/// HTTP/1.x chunked and raw sinks raise from inside it when the transport
/// write fails. `Stream` catches that and reports it here, so a handler can
/// stop producing instead of looping against a dead connection.
///
/// Caveat: the HTTP/2 and HTTP/3 sinks swallow transport errors internally, so
/// on those protocols `Disconnected` is not observable and this reports `Sent`
/// even after the peer is gone. Fixing that needs a change in `server`.
pub async fn Stream::try_send(self : Stream, event : Event) -> SendOutcome {
  self.write_lock.acquire()
  defer self.write_lock.release()
  let ok = try {
    self.sink.write(@utf8.encode(event.encode()))
    true
  } catch {
    _ => false
  }
  if ok {
    Sent
  } else {
    Disconnected
  }
}

///|
/// Send a keep-alive comment.
pub async fn Stream::keep_alive(self : Stream) -> Unit {
  ignore(self.try_keep_alive())
}

///|
/// Send a keep-alive comment and report whether it reached the sink.
pub async fn Stream::try_keep_alive(self : Stream) -> SendOutcome {
  self.write_lock.acquire()
  defer self.write_lock.release()
  let ok = try {
    self.sink.write(@utf8.encode(Event::ping(comment="keep-alive").encode()))
    true
  } catch {
    _ => false
  }
  if ok {
    Sent
  } else {
    Disconnected
  }
}

///|
/// Run a producer over this stream with automatic heartbeats.
///
/// A browser `EventSource` reconnects when the connection drops, but a
/// connection that dies silently behind a proxy is never noticed without
/// traffic. The WHATWG wire format has no in-band ping, so the keep-alive is a
/// comment line (`: keep-alive\n\n`), which every client ignores.
///
/// The loop:
/// - runs `producer(self)` in a child task;
/// - emits a heartbeat every `heartbeat_interval_ms` while it runs
///   (`0` disables heartbeats);
/// - ends as soon as a heartbeat write reports `Disconnected`, even when the
///   producer itself ignores send outcomes, and cancels the producer then.
///
/// The producer ends the run by returning; a producer that wants to stop early
/// can simply return after observing `Disconnected` from `try_send`.
pub async fn Stream::run(
  self : Stream,
  producer : async (Stream) -> Unit,
  heartbeat_interval_ms~ : Int32 = 15_000,
) -> Unit {
  if heartbeat_interval_ms <= 0 {
    producer(self) catch {
      _ => ()
    }
    return
  }
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      for ;; {
        @async.sleep(heartbeat_interval_ms)
        match self.try_keep_alive() {
          Sent => ()
          Disconnected => {
            // The peer is gone. Cancel the producer instead of leaving it to
            // write into a dead connection forever.
            group.return_immediately()
            return
          }
        }
      }
    })
    // The producer runs in the group body: when it returns the group ends and
    // cancels the heartbeat task.
    producer(self) catch {
      _ => ()
    }
    group.return_immediately()
  })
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
