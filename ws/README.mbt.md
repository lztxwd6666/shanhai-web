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
