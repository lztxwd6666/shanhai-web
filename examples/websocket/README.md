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

Any WebSocket client works: a browser, `websocat`, or `wscat`.

### Full interoperability check

From the repository root, with `websockets` installed, build the release
binary that the smoke script expects:

```sh
moon build examples/websocket --target native --release --frozen --target-dir _build/ws_example
python3 -B scripts/load/ws_smoke.py
```

The script starts its own loopback server on an ephemeral port, so the server
from `moon run` isn't needed. It checks echoing both with and without
`permessage-deflate`. In both modes, the independent client requires a Pong
before it sends the rest of a fragmented UTF-8 message, then checks that the
server echoes the whole message. It also sends text and binary messages on
one connection in each mode, including an empty message of each type. Each
echo must preserve its exact payload and type, and the next text message
must still be delivered on the same connection.
