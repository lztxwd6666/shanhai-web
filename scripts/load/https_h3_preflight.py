#!/usr/bin/env python3
"""Verify bind-free managed preflight, then trust the same live config."""

import asyncio
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3


async def verify_live(binary, work, env, port):
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
    )
    node = None
    try:
        ready = (await asyncio.wait_for(server.stderr.readline(), 4)).strip()
        assert ready == f"combined HTTPS/H3 ready port={port}".encode(), ready
        ca = work / "ca.pem"
        node = await asyncio.create_subprocess_exec(
            "node", str(Path(__file__).with_name("https_h3_hosts.mjs").resolve()),
            str(port), str(ca),
        )
        assert await asyncio.wait_for(node.wait(), 8) == 0
        await asyncio.wait_for(check_http3(
            port, ca, server_name="staff.catalog.localhost", host_label=b"staff",
            checked_host_alt_svc=[],
        ), 5)
        server.terminate()
        assert await asyncio.wait_for(server.wait(), 5) in (0, -signal.SIGTERM)
    finally:
        for child in (node, server):
            if child is not None and child.returncode is None:
                child.kill()
                await child.wait()


def verify(binary, work, library):
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_H3_DISCOVERY_DEMO="1",
               SHANHAI_H3_COMBINED_HOSTS="1", SHANHAI_QUICHE_LIB=str(library))
    # These are ordinary owned sockets with no traffic. The requested port
    # is valid but unavailable to a second owner until we release it.
    with socket.socket() as tcp, socket.socket(type=socket.SOCK_DGRAM) as udp:
        tcp.bind((HOST, 0))
        tcp.listen()
        port = tcp.getsockname()[1]
        udp.bind((HOST, port))
        env["SHANHAI_PORT"] = str(port)
        result = subprocess.run(
            [binary, "--check-config"], cwd=work, env=env, check=True,
            capture_output=True, text=True, timeout=5,
        )
        assert not result.stderr, result.stderr
        heading, *lines = result.stdout.splitlines()
        assert heading == "combined HTTPS/H3 prepared (no listeners)"
        assert len(lines) == 4
        fields = dict(line.split("=", 1) for line in lines)
        assert set(fields) == {"openssl", "libquiche", "h2_requested", "h2_configured"}
        assert fields["openssl"].startswith("OpenSSL ") and fields["libquiche"] != "unknown"
        assert fields["h2_requested"] == fields["h2_configured"] == "true"
        print(f"verified no bind on reserved TCP/UDP port: {fields['openssl']}; "
              f"libquiche {fields['libquiche']}; H2 requested and configured")

    asyncio.run(verify_live(binary, work, env, port))
    print("verified same port, routes, certificates and config with Node HTTPS/2 and aioquic HTTP/3")


if __name__ == "__main__":
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-pair-preflight-") as directory:
        work = Path(directory) / "fixture"
        prepare(work, alt_localhost=True)
        verify(binary, work, library)
