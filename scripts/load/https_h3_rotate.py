#!/usr/bin/env python3
"""Check retained and fresh verified sessions across one managed rotation."""

import asyncio
import os
from pathlib import Path
import signal
import socket
import ssl
import tempfile

from aioquic.asyncio import connect
from aioquic.h3.events import DataReceived, HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from cryptography.hazmat.primitives.serialization import Encoding

from client_default_loopback import run_checked
from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, SERVER_NAME
from response_trailers import ReportClient


def stage_certificates(work):
    before = prepare(work)
    run_checked([
        "openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
        "-keyout", "replacement.key", "-out", "replacement.csr",
    ], cwd=work)
    run_checked([
        "openssl", "x509", "-req", "-in", "replacement.csr", "-CA", "ca.pem",
        "-CAkey", "ca.key", "-CAserial", "ca.srl", "-days", "2", "-extfile",
        "server.ext", "-out", "replacement.pem",
    ], cwd=work)
    after = ssl.PEM_cert_to_DER_cert((work / "replacement.pem").read_text())
    assert before != after
    (work / "before.der").write_bytes(before)
    (work / "after.der").write_bytes(after)
    return before, after


async def report(client, port, expected_id):
    stream = client._quic.get_next_available_stream_id()
    assert stream == expected_id
    client.http.send_headers(stream, [
        (b":method", b"GET"), (b":scheme", b"https"),
        (b":authority", f"{SERVER_NAME}:{port}".encode()), (b":path", b"/"),
    ], end_stream=True)
    client.transmit()
    head = await client.events.get()
    assert isinstance(head, HeadersReceived) and head.stream_id == stream
    assert dict(head.headers)[b":status"] == b"200" and not head.stream_ended
    body = bytearray()
    while True:
        event = await client.events.get()
        assert isinstance(event, DataReceived) and event.stream_id == stream
        body.extend(event.data)
        if event.stream_ended:
            break
    assert body == b"hello from the same origin"


def peer_leaf(client):
    return client._quic.tls.peer_certificates[0].public_bytes(Encoding.DER)


async def verify(binary, work, library, before, after):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_H3_DISCOVERY_DEMO="1",
               SHANHAI_H3_ROTATE_PROOF="1", SHANHAI_QUICHE_LIB=str(library),
               SHANHAI_SHUTDOWN_TIMEOUT_MS="4000")
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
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
            str(work / "before.der"), str(work / "after.der"),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        )

        def verified_h3():
            cfg = QuicConfiguration(
                is_client=True, alpn_protocols=["h3"], server_name=SERVER_NAME,
                cafile=str(ca), verify_mode=ssl.CERT_REQUIRED, idle_timeout=6,
            )
            return connect(HOST, port, configuration=cfg, create_protocol=ReportClient)

        async with verified_h3() as old:
            assert peer_leaf(old) == before
            await report(old, port, 0)
            assert (await node.stdout.readline()).strip() == b"retained HTTPS/2 certificate A ready"
            (work / "replace-fixture-pair").touch()
            assert (await server.stderr.readline()).strip() == b"combined replacement published"
            node.stdin.write(b"published\n")
            await node.stdin.drain()
            node.stdin.close()
            async with verified_h3() as fresh:
                assert peer_leaf(fresh) == after
                await report(fresh, port, 0)
                assert peer_leaf(old) == before
                await report(old, port, 4)
            assert (await node.stdout.readline()).strip() == b"fresh HTTPS/2 certificate B and retained A report verified"
        assert await node.wait() == 0
        server.terminate()
        assert await asyncio.wait_for(server.wait(), 5) in (0, -signal.SIGTERM)
        with socket.socket() as tcp, socket.socket(type=socket.SOCK_DGRAM) as udp:
            tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            tcp.bind((HOST, port))
            udp.bind((HOST, port))
    finally:
        for child in (node, server):
            if child is not None and child.returncode is None:
                child.kill()
                await child.wait()


if __name__ == "__main__":
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-pair-rotate-") as directory:
        work = Path(directory) / "fixture"
        before, after = stage_certificates(work)
        asyncio.run(asyncio.wait_for(verify(binary, work, library, before, after), 14))
    print("verified exact old/new HTTPS/2 and HTTP/3 leaves, retained reports, and paired port release")
