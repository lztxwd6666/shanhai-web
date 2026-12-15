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

`accept` builds the 101 response, includes the negotiated extension when
provided, and runs the loop over the upgraded connection.

## permessage-deflate

`negotiate(req)` picks the first supported offer across all
`Sec-WebSocket-Extensions` fields. It declines unsupported or repeated
parameters, including `server_max_window_bits` (the encoder has a fixed
window), and returns `None` without zlib. The connection still works
without compression.

Each direction starts with a fresh window per message. The response includes
both `server_no_context_takeover` and `client_no_context_takeover`; otherwise a
client can refer to earlier messages that the one-shot inflater no longer has.
See [RFC 7692 §§7.1–7.2](https://www.rfc-editor.org/rfc/rfc7692#section-7.1)
and [RFC 6455 §11.3.2](https://www.rfc-editor.org/rfc/rfc6455#section-11.3.2).

`send_text_compressed` compresses a message when that makes it smaller and sets
RSV1; `recv` decompresses a message whose first frame had RSV1. Decompression is
capped at the connection's `max_message`, so a small compressed frame cannot
expand without bound.

The frame codec preserves RSV1 and rejects RSV2/RSV3: RSV1 belongs to this
extension, and an unknown reserved bit is a protocol error.
