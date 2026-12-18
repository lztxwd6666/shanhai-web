# One WebSocket control-frame exchange

This native loopback example owns one TCP connection. It verifies the opening
with `exchange_client_opening`, sends a masked Ping with fresh system randomness,
checks the matching Pong, and exchanges a masked normal Close (1000) before
releasing TCP. The independent Python peer also checks the close code it
received. Both programs have short deadlines.

Reproduce with MoonBit and an already-installed Python 3.11+ and
`websockets` (verified with 16.0). The Python library is only the independent
verification peer, not a framework or example build dependency.

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn -j 1
python3 examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe
```

The checker binds to an ephemeral 127.0.0.1 port and passes that port to the
example. This is intentionally one fixed control exchange, not a reusable
client session or a general-purpose frame reader. It does not demonstrate TLS,
application messaging, fragmentation, extensions, keepalive, or reconnects.
