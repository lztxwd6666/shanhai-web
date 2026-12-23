#!/usr/bin/env python3
"""Verify a buffered report upload and its separate terminal metadata."""

import asyncio
import os
from pathlib import Path
import signal
import ssl
import tempfile

from aioquic.asyncio import connect
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, SERVER_NAME
from response_trailers import ReportClient


async def verify_h3(port, ca):
    config = QuicConfiguration(
        is_client=True, alpn_protocols=["h3"], server_name=SERVER_NAME,
        cafile=str(ca), verify_mode=ssl.CERT_REQUIRED, idle_timeout=4,
    )
    async with connect(HOST, port, configuration=config, create_protocol=ReportClient) as client:
        stream = client._quic.get_next_available_stream_id()
        body = b"oak\nmaple\n"
        client.http.send_headers(stream, [
            (b":method", b"POST"), (b":scheme", b"https"),
            (b":authority", f"{SERVER_NAME}:{port}".encode()),
            (b":path", b"/report-completion"), (b"trailer", b"x-report-rows"),
            (b"content-length", str(len(body)).encode()),
        ])
        client.http.send_data(stream, body, end_stream=False)
        client.http.send_headers(stream, [(b"x-report-rows", b"2")], end_stream=True)
        client.transmit()
        head = await client.events.get()
        assert isinstance(head, HeadersReceived) and head.stream_id == stream
        assert dict(head.headers)[b":status"] == b"200" and not head.stream_ended
        receipt = bytearray()
        while True:
            event = await client.events.get()
            assert isinstance(event, DataReceived) and event.stream_id == stream
            receipt.extend(event.data)
            if event.stream_ended:
                break
        assert receipt == body + b"trailers=2\ninitial=absent\n"
    print("verified HTTP/3 terminal request HEADERS and separate initial fields")


async def verify(binary, work, library):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_H3_DISCOVERY_DEMO="1", SHANHAI_QUICHE_LIB=str(library))
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stderr=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.DEVNULL,
    )
    node = None
    try:
        key, _, actual = (await asyncio.wait_for(server.stderr.readline(), 4)).strip().partition(b"=")
        assert key == b"combined HTTPS/H3 ready port" and actual.isdigit()
        port = int(actual)
        assert 0 < port <= 65535
        ca = work / "ca.pem"
        node = await asyncio.create_subprocess_exec(
            "node", str(Path(__file__).with_suffix(".mjs").resolve()), str(port), str(ca),
        )
        assert await asyncio.wait_for(node.wait(), 5) == 0
        await asyncio.wait_for(verify_h3(port, ca), 5)
        server.terminate()
        assert await asyncio.wait_for(server.wait(), 5) in (0, -signal.SIGTERM)
    finally:
        for child in (node, server):
            if child is not None and child.returncode is None:
                child.kill()
                await child.wait()


if __name__ == "__main__":
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-request-trailers-") as directory:
        work = Path(directory) / "fixture"
        prepare(work)
        asyncio.run(verify(binary, work, library))
