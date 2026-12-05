# shanhai/ws

WebSocket framing and handshake (RFC 6455).

```moonbit nocheck
let key = validate(req) catch { _ => return Response::text("bad").status(400) }
upgrade_response(req, key)               // 101 with Sec-WebSocket-Accept
```

- `encode` / `decode` are byte-array functions, usable over any transport.
- Masking rules are enforced by direction: clients mask, servers must not.
- Reserved bits, control-frame size, and fragmentation are validated.
- `Conn` assembles fragmented messages, answers pings, and handles close.

## Serving a WebSocket

```moonbit nocheck
app.get("/chat", req => {
  let key = @ws.validate(req) catch { _ => return @web.Response::text("bad").status(400) }
  let deflate = @ws.negotiate(req)
  @ws.accept(req, key, deflate?=deflate, async fn(conn) {
    while conn.recv() is Some(message) {
      conn.send_text(@utf8.decode_lossy(message.payload))
    }
  })
})
```

`accept` builds the 101 response, echoes `Sec-WebSocket-Extensions` when the
client offered `permessage-deflate`, and runs the loop over the upgraded
connection.

## permessage-deflate

`negotiate(req)` returns the extension when the client offered it.
`send_text_compressed` compresses a message when that makes it smaller and sets
RSV1; `recv` decompresses a message whose first frame had RSV1. Decompression is
capped at the connection's `max_message`, so a small compressed frame cannot
expand without bound.

The frame codec preserves RSV1 and rejects RSV2/RSV3: RSV1 belongs to this
extension, and an unknown reserved bit is a protocol error.
