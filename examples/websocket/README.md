# websocket

A WebSocket echo server with `permessage-deflate`.

```bash
moon run examples/websocket --target native
```

The default port is 8083 (`SHANHAI_PORT` overrides it); the endpoint is `/ws`.
The server accepts compression when the client offers it, so a client that asks
for `permessage-deflate` gets it, and one that does not still works.

## Verify

With the Python `websockets` library (the same client the CI interop job uses):

```bash
python3 -m pip install websockets
python3 - <<'PY'
import asyncio, websockets

async def main():
    async with websockets.connect("ws://127.0.0.1:8083/ws") as ws:
        await ws.send("hello")
        print(await ws.recv())          # hello

asyncio.run(main())
PY
```

`scripts/load/ws_smoke.py` runs the full check, with and without the
compression extension. Any WebSocket client works: a browser, `websocat`, or
`wscat`.
