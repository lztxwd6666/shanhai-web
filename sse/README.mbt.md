# shanhai/sse

Server-Sent Events (the WHATWG event-stream format).

```moonbit nocheck
Event::new(data="{\"tick\":1}", kind="tick", id="1").encode()
// "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"

Event::ping(comment="keep-alive").encode()   // ": keep-alive\n\n"
```

Sending each event as its own chunk is the server's job: a client dispatches an
event when it reads the blank line, so a single buffered body would not stream.
`Stream` writes events through a `BodySink`.
