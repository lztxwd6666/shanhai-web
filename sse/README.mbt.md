# shanhai/sse

Server-Sent Events ([WHATWG HTML §9.2](https://html.spec.whatwg.org/multipage/server-sent-events.html)).

```moonbit nocheck
Event::new(data="{\"tick\":1}", kind="tick", id="1").encode()
// "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"

Event::ping(comment="keep-alive").encode()   // ": keep-alive\n\n"
```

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

## Serving and resuming events

`response` returns a streaming `@web.Response` with the headers from
`headers()`: `Content-Type: text/event-stream`, `Cache-Control: no-cache`
and `X-Accel-Buffering: no`. The server controls connection persistence and
framing. A browser resends its most recent nonempty event ID as
`Last-Event-ID`. Read it with `last_event_id`; the application owns replay.

```moonbit nocheck
app.get("/events", req => {
  let resume_from = @sse.last_event_id(req)
  @sse.response(async fn(stream) {
    for event in events_after(resume_from) {
      if stream.try_send(event) is Disconnected {
        return
      }
    }
  })
})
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
failure cancels the producer.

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
automatic heartbeats without cancelling the producer's remaining work.
