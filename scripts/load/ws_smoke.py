#!/usr/bin/env python3
"""WebSocket interop: echo and Ping/Pong with and without permessage-deflate.

Uses the `websockets` library, an independent implementation that enables
permessage-deflate by default. A pass proves the handshake, the frame codec, and
the extension negotiation against a client Shanhai did not write.
"""
import asyncio
import os
import socket
import subprocess
import sys
import time

import websockets


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


def wait(port):
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close(); return
        except OSError:
            time.sleep(0.05)
    raise SystemExit("server did not start")


def negotiated(ws):
    # websockets >= 14 exposes the upgrade response on .response.
    response = getattr(ws, "response", None)
    headers = response.headers if response is not None else ws.response_headers
    return headers.get("Sec-WebSocket-Extensions", "")


async def ping_between_fragments(ws):
    async def fragments():
        yield "山"
        # websockets writes the first nonfinal fragment before requesting
        # the next item. Hold the continuation until the matching Pong.
        pong = await ws.ping(b"mid-message")
        await asyncio.wait_for(pong, timeout=2)
        yield "海 websocket"

    await ws.send(fragments())
    return await asyncio.wait_for(ws.recv(), timeout=2)


async def check_mixed_echo(ws, mode):
    # Empty messages are data, not EOF, and preserve the text/binary type.
    messages = ("catalog", bytes([0, 1, 127, 128, 255]), "", b"", "after empty")
    for message in messages:
        await ws.send(message)
        reply = await asyncio.wait_for(ws.recv(), timeout=2)
        if type(reply) is not type(message) or reply != message:
            return f"mixed echo mismatch ({mode}): expected {message!r}, got {reply!r}"
    print(f"{mode}: exact mixed echo including empty text and binary")
    return None


async def run(port):
    failures = []
    # Compression on (the library's default): exercises permessage-deflate.
    async with websockets.connect(
        f"ws://127.0.0.1:{port}/ws", ping_interval=None
    ) as ws:
        extension = negotiated(ws)
        print(f"deflate on: {extension!r}")
        if {part.strip() for part in extension.split(";")} != {
            "permessage-deflate", "server_no_context_takeover", "client_no_context_takeover"
        }:
            failures.append(f"unexpected negotiated compression: {extension!r}")
        if failure := await check_mixed_echo(ws, "deflate on"):
            failures.append(failure)
        await ws.send("hello websocket")
        reply = await ws.recv()
        print(f"deflate on: {reply!r}")
        if reply != "hello websocket":
            failures.append(f"echo mismatch (deflate): {reply!r}")
        # A longer, highly compressible payload must also round trip.
        big = "abc" * 5000
        # Repeat identical text on the *same* connection: reusing a compression
        # dictionary between these messages is not compatible with our inflater.
        for message in (big, big, ["山", "海", " websocket"]):
            await ws.send(message)
            expected = message if isinstance(message, str) else "".join(message)
            if await ws.recv() != expected:
                failures.append("repeated or fragmented echo mismatch (deflate)")
        if await ping_between_fragments(ws) != "山海 websocket":
            failures.append("fragmented echo after Pong mismatch (deflate)")
    # Compression off: the client omits the extension.
    async with websockets.connect(
        f"ws://127.0.0.1:{port}/ws", compression=None, ping_interval=None
    ) as ws:
        if negotiated(ws):
            failures.append("compression negotiated despite compression=None")
        if failure := await check_mixed_echo(ws, "deflate off"):
            failures.append(failure)
        await ws.send("plain hello")
        reply = await ws.recv()
        print(f"deflate off: {reply!r}")
        if reply != "plain hello":
            failures.append(f"echo mismatch (plain): {reply!r}")
        if await ping_between_fragments(ws) != "山海 websocket":
            failures.append("fragmented echo after Pong mismatch (plain)")
    return failures


def main():
    bin_path = "_build/ws_example/native/release/build/examples/websocket/websocket.exe"
    port = free_port()
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen([bin_path], env=env, stdout=subprocess.DEVNULL)
    try:
        wait(port)
        failures = asyncio.run(asyncio.wait_for(run(port), timeout=15))
    finally:
        server.kill(); server.wait(timeout=5)
    if failures:
        for f in failures:
            print(f"FAIL: {f}", file=sys.stderr)
        return 1
    print("websocket smoke: mixed echo and mid-message Pong passed with and without deflate")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
