#!/usr/bin/env python3
"""Exercise one owned report response over HTTPS/1.1, HTTPS/2 and HTTP/3."""

import asyncio
import os
from pathlib import Path
import ssl
import tempfile

from aioquic.asyncio import connect, QuicConnectionProtocol
from aioquic.h3.connection import H3Connection
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, SERVER_NAME


class ReportClient(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.http = H3Connection(self._quic)
        self.events = asyncio.Queue()

    def quic_event_received(self, event):
        for item in self.http.handle_event(event):
            self.events.put_nowait(item)


async def verify_h3(port, ca):
    config = QuicConfiguration(
        is_client=True, alpn_protocols=["h3"], server_name=SERVER_NAME,
        cafile=str(ca), verify_mode=ssl.CERT_REQUIRED, idle_timeout=4,
    )
    async with connect(HOST, port, configuration=config, create_protocol=ReportClient) as client:
        stream = client._quic.get_next_available_stream_id()
        client.http.send_headers(stream, [
            (b":method", b"GET"), (b":scheme", b"https"),
            (b":authority", f"{SERVER_NAME}:{port}".encode()),
            (b":path", b"/report"),
        ], end_stream=True)
        client.transmit()
        head = await client.events.get()
        assert isinstance(head, HeadersReceived) and head.stream_id == stream and not head.stream_ended
        fields = dict(head.headers)
        assert fields[b":status"] == b"200" and fields[b"trailer"] == b"x-report-rows"
        assert b"x-report-rows" not in fields and b"content-length" not in fields
        body = bytearray()
        event = await client.events.get()
        while isinstance(event, DataReceived):
            assert event.stream_id == stream and not event.stream_ended
            body.extend(event.data)
            event = await client.events.get()
        assert body == b"catalog: available\narchive: available\n"
        assert isinstance(event, HeadersReceived) and event.stream_id == stream and event.stream_ended
        assert event.headers == [(b"x-report-rows", b"2")]
    print("verified HTTP/3 body then one terminal trailer HEADERS")


async def verify(binary, work, library):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_H3_DISCOVERY_DEMO="1", SHANHAI_REPORT_WRITE_PROOF="1",
               SHANHAI_QUICHE_LIB=str(library))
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
        await asyncio.wait_for(server.wait(), 5)
        lines = (await server.stderr.read()).splitlines()
        expected = []
        for wire in (b"HTTP/1.1", b"HTTP/2", b"HTTP/3"):
            expected.extend([
                b"report trailers completed " + wire,
                b"local report write " + wire + b" 200 /report",
                b"legacy report completed 200 /report",
            ])
        assert lines == expected, lines
        print("verified one local write and unchanged legacy completed event per transport")
    finally:
        if node is not None and node.returncode is None:
            node.kill()
            await node.wait()
        if server.returncode is None:
            server.terminate()
            try:
                await asyncio.wait_for(server.wait(), 5)
            except TimeoutError:
                server.kill()
                await server.wait()
                raise


if __name__ == "__main__":
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-trailer-report-") as directory:
        work = Path(directory) / "fixture"
        prepare(work)
        asyncio.run(verify(binary, work, library))
