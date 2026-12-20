# One WebSocket text and control exchange

This native loopback example owns one TCP connection. It verifies the opening
with `exchange_client_opening`, sends one masked UTF-8 text frame using
`encode_client_text`, and checks the exact reply with `decode_client_text`.
The checker runs two exchanges: a Ping/Pong followed by a client-initiated
Close (1000), and a server-initiated Close (1000) with reason `catalog complete`.
In the second exchange the client checks the exact Close payload, echoes it
with a fresh mask, and releases TCP. The independent Python peer verifies the
received text, close code, and reason. Both programs have short deadlines.

Reproduce with MoonBit and an already-installed Python 3.11+ and
`websockets` (verified with 16.0). The Python library is only the independent
verification peer, not a framework or example build dependency.

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn -j 1
python3 examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe
```

The checker binds to an ephemeral 127.0.0.1 port and passes that port to the
example. These are fixed exchanges, not a reusable client session or a
general-purpose frame reader. It does not demonstrate TLS, fragmentation,
extensions, keepalive, or reconnects.
