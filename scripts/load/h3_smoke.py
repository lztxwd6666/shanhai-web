#!/usr/bin/env python3
"""Verify two decoded HTTP/3 responses from examples/h3 using aioquic.

Requires pip install aioquic and SHANHAI_QUICHE_LIB pointing to libquiche.
Run from the repository root after building the release example.
"""
import asyncio
import json
import os
import socket
import ssl
import subprocess
import sys

HOST = "127.0.0.1"
TIMEOUT = 10


def free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((HOST, 0))
        return sock.getsockname()[1]


def verify(path, headers, body):
    # Never accept a string found somewhere in a raw QUIC stream: HTTP/3
    # control frames and QPACK header bytes are not response content.
    statuses = [v for k, v in headers if k == b":status"]
    if statuses != [b"200"]:
        raise ValueError(f"{path}: expected one :status 200, got {statuses!r}")
    media = dict(headers).get(b"content-type", b"").split(b";", 1)[0].strip().lower()
    if path == "/":
        if media != b"text/plain" or body != b"hello over h3":
            raise ValueError(f"{path}: unexpected {media!r} response {body!r}")
    else:
        expected = {"id": "7", "greeting": "welcome over QUIC"}
        if media != b"application/json" or json.loads(body) != expected:
            raise ValueError(f"{path}: unexpected {media!r} response {body!r}")
    print(f"h3 GET {path} -> 200 {body!r}")


async def check_http3(port):
    # Keep the explicit skip path usable even without the optional client.
    from aioquic.asyncio import connect
    from aioquic.asyncio.protocol import QuicConnectionProtocol
    from aioquic.h3.connection import H3Connection
    from aioquic.h3.events import DataReceived, HeadersReceived
    from aioquic.quic.configuration import QuicConfiguration
    from aioquic.quic.events import ConnectionTerminated, StreamReset

    class Client(QuicConnectionProtocol):
        def __init__(self, quic, **kwargs):
            super().__init__(quic, **kwargs)
            # Initialize before the handshake so incoming control streams and
            # QPACK instructions reach the same decoder as the response.
            self.http = H3Connection(quic)
            self.stream_id = quic.get_next_available_stream_id()
            self.events = asyncio.Queue()

        def quic_event_received(self, event):
            if isinstance(event, ConnectionTerminated) or (
                isinstance(event, StreamReset) and event.stream_id == self.stream_id
            ):
                self.events.put_nowait(event)
                return
            for item in self.http.handle_event(event):
                if (
                    isinstance(item, (HeadersReceived, DataReceived))
                    and item.stream_id == self.stream_id
                ):
                    self.events.put_nowait(item)

        async def get(self, path):
            self.http.send_headers(
                self.stream_id,
                [
                    (b":method", b"GET"),
                    (b":scheme", b"https"),
                    (b":authority", f"{HOST}:{port}".encode()),
                    (b":path", path.encode()),
                ],
                end_stream=True,
            )
            self.transmit()
            headers = []
            body = bytearray()
            while True:
                event = await self.events.get()
                if isinstance(event, HeadersReceived):
                    headers.extend(event.headers)
                elif isinstance(event, DataReceived):
                    body.extend(event.data)
                else:
                    raise ConnectionError(f"{path}: stream ended early: {event!r}")
                if event.stream_ended:
                    verify(path, headers, bytes(body))
                    return

    cfg = QuicConfiguration(
        is_client=True,
        alpn_protocols=["h3"],
        verify_mode=ssl.CERT_NONE,  # Loopback fixture uses a self-signed cert.
        idle_timeout=5,
    )
    for path in ("/", "/users/7"):
        async with connect(
            HOST, port, configuration=cfg, create_protocol=Client
        ) as client:
            await client.get(path)


def main():
    if not os.environ.get("SHANHAI_QUICHE_LIB"):
        if os.environ.get("SHANHAI_H3_ALLOW_SKIP") == "1":
            print("SKIP: SHANHAI_QUICHE_LIB not set", file=sys.stderr)
            return 77
        print(
            "ERROR: SHANHAI_QUICHE_LIB is not set. Set it to the libquiche "
            "path, or set SHANHAI_H3_ALLOW_SKIP=1 to skip explicitly.",
            file=sys.stderr,
        )
        return 1
    binary = "_build/h3_example/native/release/build/examples/h3/h3.exe"
    port = free_udp_port()
    env = dict(os.environ, SHANHAI_HOST=HOST, SHANHAI_PORT=str(port))
    server = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL)
    try:
        # Include the QUIC handshake, both requests and connection teardown
        # in one deadline. A separate UDP readiness probe can itself hang.
        asyncio.run(asyncio.wait_for(check_http3(port), timeout=TIMEOUT))
        print("http3 smoke: ok")
        return 0
    except asyncio.TimeoutError:
        print(f"FAIL: HTTP/3 did not finish within {TIMEOUT}s", file=sys.stderr)
        return 1
    except (ConnectionError, ValueError) as exc:
        print(f"FAIL: HTTP/3: {exc}", file=sys.stderr)
        return 1
    finally:
        server.kill()
        server.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
