# One WebSocket text and control exchange

This native loopback example owns one TCP connection. It verifies the opening
with `exchange_client_opening`, sends one masked UTF-8 text frame using
`encode_client_text`, and checks the exact reply with `decode_client_text`.
It then verifies a Ping/Pong and exchanges a normal Close (1000) before
releasing TCP. It uses fresh system randomness for every outgoing mask. The
independent Python peer checks the exact received text and close code. Both
programs have short deadlines.

Reproduce with MoonBit and an already-installed Python 3.11+ and
`websockets` (verified with 16.0). The Python library is only the independent
verification peer, not a framework or example build dependency.

```sh
moon build examples/ws_client_probe --target native --frozen --deny-warn -j 1
python3 examples/ws_client_probe/check.py _build/native/debug/build/examples/ws_client_probe/ws_client_probe.exe
```

The checker binds to an ephemeral 127.0.0.1 port and passes that port to the
example. This is one fixed exchange, not a reusable client session or a
general-purpose frame reader. It does not demonstrate TLS, fragmentation,
extensions, keepalive, or reconnects.
