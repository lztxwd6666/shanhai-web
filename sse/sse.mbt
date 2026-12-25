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
  priv control_only : Bool
}

///|
/// Build an application event, including an intentional empty payload.
/// Empty data with a comment and no kind is a silent keep-alive.
pub fn Event::new(
  data~ : String,
  kind? : String,
  id? : String,
  retry? : Int32,
  comment? : String,
) -> Event {
  { kind, data, id, retry, comment, control_only: false, }
}

///|
/// Serialize a JSON value as an application event, using the usual metadata
/// options. The browser receives JSON text in the event's data.
pub fn[T : @json.ToJson] Event::json(
  value : T,
  kind? : String,
  id? : String,
  retry? : Int32,
  comment? : String,
) -> Event {
  Event::new(data=value.to_json().stringify(), kind?, id?, retry?, comment?)
}

///|
/// Update the client's resume ID or retry delay (milliseconds) without
/// dispatching an application event.
/// An empty ID clears the resume point; omitted settings remain unchanged.
pub fn Event::control(id? : String, retry? : Int32) -> Event {
  { kind: None, data: "", id, retry, comment: None, control_only: true, }
}

///|
/// Write one data field from a borrowed view of the payload.
fn write_data_line(out : @buffer.Buffer, line : StringView) -> Unit {
  out.write_string_utf8("data: ")
  out.write_string_utf8(line)
  out.write_string_utf8("\n")
}

///|
/// Write a data field for each line, treating CRLF as one terminator.
/// Always write the final line, even when it is empty.
fn write_data_lines(out : @buffer.Buffer, text : StringView) -> Unit {
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    let code = text.code_unit_at(i)
    if code == 0x0A || code == 0x0D {
      write_data_line(out, text[start:i])
      i += 1
      if code == 0x0D && i < text.length() && text.code_unit_at(i) == 0x0A {
        i += 1
      }
      start = i
    } else {
      i += 1
    }
  }
  write_data_line(out, text[start:])
}

///|
/// Serialize the event as the bytes a server writes.
pub fn Event::encode(self : Event) -> String {
  let out = @buffer.Buffer()
  match self.comment {
    Some(c) => {
      out.write_string_utf8(": ")
      // A comment is a single line; fold any embedded line break into a space.
      write_comment_line(out, c)
      out.write_string_utf8("\n")
    }
    None => ()
  }
  // WHATWG HTML §9.2.6: EventSource ignores an id containing U+0000.
  // An empty id, in contrast, must reach the client to clear its resume point.
  match self.id {
    Some(id) if !id.contains("\u{00}") => {
      out.write_string_utf8("id: ")
      out.write_string_utf8(fold_line(id))
      out.write_string_utf8("\n")
    }
    _ => ()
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
  // Control blocks and comments with no kind or payload stay silent: an
  // empty data buffer skips dispatch before the final LF is stripped
  // (WHATWG HTML §9.2.6). An ordinary empty payload still needs its data line.
  if !self.control_only &&
    (self.comment is None || self.kind is Some(_) || self.data.length() > 0) {
    write_data_lines(out, self.data)
  }
  out.write_string_utf8("\n")
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn write_comment_line(out : @buffer.Buffer, value : StringView) -> Unit {
  let mut previous_cr = false
  for c in value {
    match c {
      '\n' if previous_cr => ()
      '\r' | '\n' => out.write_string_utf8(" ")
      _ => out.write_char_utf8(c)
    }
    previous_cr = c == '\r'
  }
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
  Event::new(data="", comment~)
}

///|
/// The response headers an SSE stream requires.
pub fn headers() -> @http.Headers {
  let h = @http.Headers::new()
  h.add("Content-Type", "text/event-stream")
  h.add("Cache-Control", "no-cache")
  h.add("X-Accel-Buffering", "no")
  h
}

///|
/// Serve an event stream with the standard headers. The HTTP driver owns
/// connection persistence and framing. Unless the producer explicitly calls
/// `Stream::finish`, the sink ends only after a successful producer return.
/// Producer errors propagate to the driver. A failed sink write retains its
/// original error for this response after producer cleanup. An interrupted
/// event write or failed finish also prevents a successful end.
/// Set `heartbeat_interval_ms=0` when the producer manages its own keep-alives.
pub fn response(
  producer : async (Stream) -> Unit,
  heartbeat_interval_ms~ : Int32 = 15_000,
) -> @web.Response {
  let mut result = @web.Response::stream(async fn(sink) {
    let stream = Stream::new(sink)
    stream.run(producer, heartbeat_interval_ms~)
    // Wait for the current writer before deciding whether the stream ended.
    // finish skips retrying a sink made unusable by a previous failure.
    stream.finish()
    match stream.state {
      Failed(error) => raise error
      Interrupted => raise Failure("SSE event write interrupted")
      FinishFailed => raise Failure("SSE stream finish failed")
      _ => ()
    }
  })
  headers().each(fn(name, value) { result = result.header(name, value) })
  result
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
priv enum StreamState {
  Open
  Finished
  Failed(Error)
  Interrupted
  FinishFailed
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
  priv mut state : StreamState
}

///|
/// Build an SSE stream over a body sink.
pub fn Stream::new(sink : &@web.BodySink) -> Stream {
  { sink, write_lock: @async.Mutex::Mutex(), state: Open, }
}

///|
/// Whether a write reached the sink. A sink that silently drops data cannot
/// report a disconnect; `Sent` is not a delivery acknowledgement from the peer.
#derive(Eq, Debug)
pub(all) enum SendOutcome {
  /// The event was handed to the sink in one piece.
  Sent
  /// The stream ended or the sink raised. Stop producing.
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
/// Send one event and report whether the sink accepted it. If the sink
/// raises or the write is interrupted, the stream stops attempting further
/// writes. Cancellation before acquiring the write lock leaves it usable.
pub async fn Stream::try_send(self : Stream, event : Event) -> SendOutcome {
  self.write_lock.acquire()
  defer self.write_lock.release()
  self.try_send_locked(event)
}

///|
/// The caller must hold the write lock.
async fn Stream::try_send_locked(self : Stream, event : Event) -> SendOutcome {
  guard self.state is Open else { return Disconnected }
  let mut written = false
  // A cancelled sink may have written part of the event. Record that while
  // still holding the lock, without masking or delaying cancellation.
  defer (if !written && self.state is Open { self.state = Interrupted })
  self.sink.write(@utf8.encode(event.encode())) catch {
    error => {
      // Keep the original error for the response owner; the producer can
      // still stop cleanly using the existing Disconnected outcome.
      self.state = Failed(error)
      return Disconnected
    }
  }
  written = true
  Sent
}

///|
/// Send a keep-alive comment.
pub async fn Stream::keep_alive(self : Stream) -> Unit {
  ignore(self.try_keep_alive())
}

///|
const KEEP_ALIVE_COMMENT : String = "keep-alive"

///|
/// Send a keep-alive comment and report whether it reached the sink.
pub async fn Stream::try_keep_alive(self : Stream) -> SendOutcome {
  self.try_send(Event::ping(comment=KEEP_ALIVE_COMMENT))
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
/// If returning interrupts a heartbeat already being written, the run fails
/// rather than reporting a complete response after a possible partial write.
/// An explicit `finish` stops the heartbeat without cancelling the producer.
pub async fn Stream::run(
  self : Stream,
  producer : async (Stream) -> Unit,
  heartbeat_interval_ms~ : Int32 = 15_000,
) -> Unit {
  if heartbeat_interval_ms <= 0 {
    producer(self)
    return
  }
  let mut interrupted_write = false
  let heartbeat = Event::ping(comment=KEEP_ALIVE_COMMENT)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      for ;; {
        @async.sleep(heartbeat_interval_ms)
        self.write_lock.acquire()
        defer self.write_lock.release()
        // A finished or interrupted stream has no more writes, but the
        // producer may still be cleaning up after its own send.
        if self.state is Finished ||
          self.state is Interrupted ||
          self.state is FinishFailed {
          return
        }
        // Cancellation while sleeping or waiting for the lock leaves the
        // sink untouched. Cancellation inside a write can leave a partial
        // chunk, so it must not be followed by normal response framing.
        match
          @async.handle_cancellation(() => self.try_send_locked(heartbeat)) {
          Some(Sent) => ()
          None => {
            interrupted_write = true
            self.state = Interrupted
            return
          }
          Some(Disconnected) => {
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
    producer(self)
    group.return_immediately()
  })
  if interrupted_write {
    raise Failure("SSE heartbeat write interrupted")
  }
}

///|
/// Wait for the current write, then finish the stream once. Subsequent sends
/// report `Disconnected` without touching the underlying sink.
pub async fn Stream::finish(self : Stream) -> Unit {
  self.write_lock.acquire()
  defer self.write_lock.release()
  if self.state is Open {
    // Do not retry a sink end that raised or was cancelled. Keep it distinct
    // from an ordinary write failure so the response can report the result.
    self.state = FinishFailed
    self.sink.end()
    self.state = Finished
  }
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
