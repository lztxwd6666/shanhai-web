# shanhai/sse

Server-Sent Events ([WHATWG HTML §9.2](https://html.spec.whatwg.org/multipage/server-sent-events.html)).

```moonbit nocheck
Event::json({ "tick": 1 }, kind="tick", id="1").encode()
// "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"

Event::ping(comment="keep-alive").encode()   // ": keep-alive\n\n"
```

`Event::json` accepts any value implementing `ToJson`, with the same metadata
options as `Event::new`. The browser still receives text in `event.data`.
Use `Event::new(data=...)` for plain text or JSON you've already serialized.

## Encoding contract

- `data` is split on CRLF, LF, and CR; each line becomes its own `data:` field.
  A payload ending in `\n` keeps a final empty line. Empty data is encoded as
  `data: \n\n` so the browser dispatches an event with an empty payload.
  This also applies when both `kind` and `comment` are set.
- A comment with empty data and no `kind`, such as `Event::ping()`, carries
  no `data:` line and dispatches no event.
  It can still update the client's `id` or `retry` value.
- For a control block without a comment or application message, use
  `Event::control(retry=2500)` to change the reconnect delay or
  `Event::control(id="")` to clear the resume point. Omitted settings stay
  unchanged. Send control blocks with the same `send` or `try_send` methods
  as application events. Without a `data:` field, they don't dispatch an event.
- `id`, `event`, and the comment are single-line fields: an embedded CR/LF is
  folded to a space, so a value cannot inject a field. An `id` containing
  U+0000 is omitted (the browser ignores it); `id=""` resets the resume point.
- `retry` is emitted only for a non-negative value. The spec accepts ASCII
  digits only, so a negative `retry` is omitted rather than clamped.

For a native client that owns a direct HTTP or verified HTTPS connection,
see [`Client::consume_sse`](../client/README.mbt.md#consume-one-sse-response).
It uses the same bounded body and caller-owned cursor behavior and supports
explicit subsequent calls rather than automatic reconnect. For endpoints
with a known exclusive checkpoint contract,
[`Client::consume_sse_batches`](../client/README.mbt.md#caller-confirmed-finite-batches)
can coordinate bounded responses only after the caller explicitly confirms
that the observed checkpoint covers accepted data. For finite responses that
should reopen even after a heartbeat-only batch, use the native
[bounded reconnecting subscription](../client/README.mbt.md#bounded-reconnecting-subscription).
It resumes the same URL from completed response IDs and stops on a bodyless
204, the configured bounds, or an error; it is not exactly-once delivery.

For the frozen plaintext entry, see
[`Client::consume_sse_once`](../client/README.mbt.md#consume-one-sse-response).
This is a permanently documented 1.x one-shot boundary: one trusted direct
plain HTTP/1.1 chunked or fixed-length response, caller-owned cursor and reconnect policy;
HTTPS, configured proxies, redirects, automatic reconnect/backoff, and
connection reuse are rejected or omitted (locked by
`client/sse_once_wbtest.mbt`). See
[Compatibility](../docs/COMPATIBILITY.md#client-transport-boundaries).

## Serving and resuming events

`response` returns a streaming `@web.Response` with the headers from
`headers()`: `Content-Type: text/event-stream`, `Cache-Control: no-cache`
and `X-Accel-Buffering: no`. The server controls connection persistence and
framing. On reconnect, EventSource sends its current ID in `Last-Event-ID`
only if it is nonempty. An empty ID sent by the server clears that value.
`last_event_id(req)` returns `None` for a missing or empty header.

The application decides what to replay. This two-event example starts from
the beginning for an absent or unrecognized ID and sends only later events
for an ID it recognizes. Use the app returned by `with_events`.

```mbt check
///|
fn with_events(app : @web.App) -> @web.App {
  app.try_get("/events", req => {
    let first = match @sse.last_event_id(req) {
      Some("1") => 1
      Some("2") => 2
      _ => 0
    }
    @sse.response(
      async fn(stream) {
        let events = [
          @sse.Event::new(data="one", id="1"),
          @sse.Event::new(data="two", id="2"),
        ]
        for i in first..<events.length() {
          if stream.try_send(events[i]) is @sse.Disconnected {
            return
          }
        }
      },
      heartbeat_interval_ms=0,
    )
  })
}

///|
async test "replay a finite stream from its current resume point" {
  let app = with_events(@web.App::new())
  let second = b"id: 2\ndata: two\n\n"
  let both = b"id: 1\ndata: one\n\nid: 2\ndata: two\n\n"
  for
    (resume_header, expected) in [
      (None, both),
      (Some(""), both),
      (Some("unknown"), both),
      (Some("1"), second),
      (Some("2"), b""),
    ] {
    let headers = @http.Headers::new()
    if resume_header is Some(id) {
      headers.add("Last-Event-ID", id)
    }
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target="/events",
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    let res = app.handle(req)
    assert_eq(res.inner().status().code, 200)
    guard res.take_stream() is Some(produce) else { fail("expected SSE") }
    let sink = @web.BufferSink::new()
    produce(sink)
    assert_eq(sink.bytes(), expected)
    assert_true(sink.is_ended())
  }
}
```

Use `Stream::new(sink)` for a custom producer. Each event is one sink
write, including its terminating blank line. On HTTP/1.1 this is one chunk.
`send` and `keep_alive` return `Unit`; `try_send` and `try_keep_alive`
return `Sent` when the sink accepted the write or `Disconnected` when
it raised or the stream already ended. Stop producing on `Disconnected`.
The outcome is local, not an acknowledgement from a browser or proxy.

## Heartbeats and completion

`response` calls `Stream::run` with a default 15-second heartbeat. Set
`heartbeat_interval_ms=0` for manual heartbeats. `keep_alive()` writes
`: keep-alive\n\n` and `Event::ping(comment="...")` sets a custom comment.
A heartbeat and an application event cannot interleave. A heartbeat write
failure cancels the producer. If an application event or heartbeat sink
write raises, the stream never attempts a subsequent write or normal end.
The producer still gets the existing `Disconnected` outcome where it calls
`try_send`, and may clean up. The `response` producer then propagates the
original sink error instead of reporting a successful body to its owner.
This also preserves typed errors from a caller-owned sink such as TestKit.
A `Disconnected` outcome caused only by a prior successful explicit
`finish()` is not a write failure.

`response` stops automatic heartbeats when the producer returns, then calls
`finish()` to end the sink once. If stopping the heartbeat interrupts an
in-flight write, the response fails rather than writing a success terminator
after a possible partial chunk. Stopping does not wait for a stalled heartbeat
write.

If an application cancels a send while the sink is writing, the sink may
have written part of the event. Later sends return `Disconnected`, and
`response` does not report a clean end even if the producer handled that
cancellation. Cancelling while waiting for the write lock leaves the stream
usable.

Producer errors propagate to the HTTP driver without a success terminator
unless the producer has already closed the sink by calling `finish()`.

Usually, let `response` end the sink by returning from the producer. An
explicit `finish()` ends it immediately after pending writes and stops
automatic heartbeats without cancelling the producer's remaining work. If the
sink cannot finish, the response fails even if the producer catches the
error to finish its own cleanup. The sink is not asked to end again.

### Verify resume over HTTP/1.1

Run the opt-in native fixture from the repository root:

```sh
moon run server/sse_interop --target native --frozen --deny-warn
```

It needs Python 3.9 or newer. The example starts its own IPv4 loopback
listener and uses Python's HTTP client to check headers, chunked framing,
and the exact event bodies across three connections. It also reads a finite
stream ending with an SSE comment and then requests `/ready` on the same
HTTP/1.1 connection, without reconnecting. Separately, Shanhai's
buffered HTTP client reads a finite first batch and obtains its checkpoint
from `consume_client_events_with_cursor` at EOF. It passes that checkpoint as
`Last-Event-ID` on a second request and verifies only the remaining event
arrives. This is explicit finite-response resume, not a live-streaming
client, automatic reconnection or durable replay. For a separate paced check
of the first event and finite body completion, see
[the loopback timing recipe](../docs/PERFORMANCE.md#paced-finite-sse-loopback-latency).

## Decode incoming events

Use a fresh `EventDecoder` for each SSE body after the caller verifies the
response is an event stream. Feed consecutive byte chunks; boundaries may fall
inside a line, a CRLF pair, or a UTF-8 character. Only a blank line dispatches
an event, so an unfinished event at EOF is discarded. The decoder does not
open a connection or schedule reconnection; `retry` lines never emit events.

```mbt check
///|
test "decode an SSE message from two chunks" {
  let decoder = @sse.EventDecoder::new()
  assert_true(decoder.feed(b"event: update\ndata: read"[:]).is_empty())
  let events = decoder.feed(b"y\n\n"[:])
  assert_eq(events.map(e => (e.kind, e.data)), [("update", "ready")])
}
```

`consume_client_events` adapts a caller-owned chunk reader to an asynchronous
event callback. Supply a total byte budget and return false from the callback
to stop after an event. It distinguishes EOF, callback stop, and byte-limit
completion. The adapter processes one stream only and does not close, connect,
or reconnect the caller's channel.

An empty `id:` field resets the current event ID. A block with only that
field does not call the event handler; subsequent messages carry an empty
`ReceivedEvent.id` until the stream sets another ID. Do not treat an empty ID
on a received message as a continuation of the previous nonempty ID.

Use `consume_client_events_with_cursor` to retrieve the last completed ID
change after EOF, including changes from blocks that contain no event data.
When continuing the same logical stream, pass the previously committed ID
as `initial_id`. Data-only events inherit it until a subsequent ID field
changes it; a seed alone never counts as an update.
At EOF, `Some("")` clears a saved cursor and `None` leaves it unchanged.
On callback stop or byte-limit completion, the cursor update is always
`None`: the reader may have decoded events the callback did not receive.
A reader or event callback may handle cancellation to clean up, but that
does not make the cancelled call successful. When the callback returns,
the adapter propagates cancellation before any subsequent event, EOF
cursor, retry hint or normal consumer-stop result.
Optionally pass `on_retry_ms` to this adapter to receive the last valid
terminated `retry:` line only after EOF, even for a control-only stream.
The [HTML event-stream field rules](https://html.spec.whatwg.org/multipage/server-sent-events.html#event-stream-interpretation)
accept ASCII digits only. Values above Int32 range are reported as
2147483647 ms; no hint is reported on a callback stop or at the byte limit.
The callback is informational: the caller still decides whether to reconnect.

For an external linear-Wasm application, see the
[socket-free SSE consumer](../scripts/wasm_http_host/sse/README.md). An
independent HTTP peer sends real UTF-8 SSE; Python owns HTTP connections and
feeds tiny bounded body chunks over stdin to a guest with no network
permission. The guest returns event receipts and an ID update while the host
owns the next explicit GET. This does not add guest sockets or promise
Wasm-GC async support.

### Verify resume over one real cleartext HTTP/2 session

```sh
moon build server/sse_interop --target native --release --frozen --deny-warn -j 1
_build/native/release/build/server/sse_interop/sse_interop.exe --h2-resume
```

The existing owned loopback fixture uses an independent Node HTTP/2 client
with prior knowledge (h2c). It reads a complete first UTF-8 event on stream 1,
uses the observed ID as Last-Event-ID on stream 3 and gets only the remaining
event, then receives /ready on stream 5 of the same session. All three streams
finish without reset and without HTTP/1 Transfer-Encoding. This is conformance
evidence, not a timing or throughput test.

### Verify automatic EventSource reconnect and stop

```sh
moon build server/sse_interop --target native --release --frozen --deny-warn -j 1
_build/native/release/build/server/sse_interop/sse_interop.exe --eventsource-resume
```

With Node.js 24's experimental built-in EventSource, this opt-in fixture
uses one EventSource on an owned IPv4 loopback URL. The client delivers the
first UTF-8 event and automatically reconnects with the observed ID. It
delivers only the next event, then closes when the endpoint returns 204 for
cursor 2. The server observer confirms exactly two 200s and one 204. The
test uses a short retry setting but does not measure reconnect timing or
claim browser-wide compatibility.
