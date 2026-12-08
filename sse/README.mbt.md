# shanhai/sse

Server-Sent Events (the WHATWG event-stream format).

```moonbit nocheck
Event::new(data="{\"tick\":1}", kind="tick", id="1").encode()
// "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"

Event::ping(comment="keep-alive").encode()   // ": keep-alive\n\n"
```

## Encoding contract

- `data` is split on CRLF, LF, and CR; each line becomes its own `data:` field.
  An event always carries at least one `data:` line, so empty data is
  `data: \n\n` (the client strips one trailing LF and dispatches empty data),
  and a payload ending in `\n` keeps a final empty line.
- A comment-only event (`Event::ping`) carries no `data:` line. The client
  dispatches no event for it, which is what makes it a safe keep-alive.
- `id`, `event`, and the comment are single-line fields: an embedded CR/LF is
  folded to a space, so a value cannot inject a field.
- `retry` is emitted only for a non-negative value. The spec accepts ASCII
  digits only, so a negative `retry` is omitted rather than clamped.

## Streaming

`Stream` writes events through a `BodySink`. Each `send` is one `write` call
with one complete event, so on HTTP/1.1 each event is its own chunk and a
client dispatches it when it reads the blank line. Sequential sends arrive in
order.

`send` and `keep_alive` keep their 1.x `Unit` return. `try_send` and
`try_keep_alive` return a `SendOutcome`: `Sent` means the sink accepted the
write; `Disconnected` means the sink raised (the peer is gone). Stop producing
on `Disconnected` instead of spinning on a dead connection.

```moonbit nocheck
app.get("/events", req => {
  let resume_from = @sse.last_event_id(req) // reconnecting EventSource
  @web.Response::stream(async fn(sink) {
    let stream = @sse.Stream::new(sink)
    for event in events_after(resume_from) {
      if stream.try_send(event) is Disconnected {
        return
      }
    }
    stream.finish()
  })
  .header("Content-Type", "text/event-stream")
  .header("Cache-Control", "no-cache")
})
```

`last_event_id` reads the `Last-Event-ID` request header a browser resends on
reconnect; an empty value counts as absent.

## Heartbeats

There is no hidden heartbeat task. The producer owns the stream, so it decides
the cadence; that keeps two writers off one sink. Use a receive timeout and
send a comment when it fires:

```moonbit nocheck
for ;; {
  match @async.with_timeout_opt(15_000, () => next_event()) {
    Some(Some(event)) => if stream.try_send(event) is Disconnected { break }
    Some(None) => break                       // source finished
    None => if stream.try_keep_alive() is Disconnected { break }
  }
}
stream.finish()
```

`keep_alive()` writes `: keep-alive\n\n`; `Event::ping(comment="...")` plus
`stream.try_send` writes any other comment.

Caveat: the HTTP/2 and HTTP/3 sinks swallow transport errors internally, so on
those protocols `Disconnected` is not observable yet.
