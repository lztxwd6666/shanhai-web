#!/usr/bin/env python3
"""Owned positive HTTPS/3 report drain after a normal SIGTERM."""

import asyncio
import os
import signal
from pathlib import Path
import socket
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3, free_udp_port

DISPATCH = b"HTTP/3 report handler dispatched"
OUTCOME = b"h3 outcome completed GET /_fixture/drain 200"


async def check(binary, work, library):
    port = free_udp_port()
    release = work / "report-ready"
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_SHUTDOWN_TIMEOUT_MS="4000",
               SHANHAI_H3_DRAIN_RELEASE=str(release))
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
    )

    async def release_after_goaway(http, sid, send_lower_headers):
        if (await server.stderr.readline()).strip() != DISPATCH:
            raise ValueError("expected an admitted report before SIGTERM")
        server.terminate()
        # aioquic 1.9.3 parses GOAWAY but has no public event for it.
        while http._received_goaway_id is None:
            await asyncio.sleep(0.01)
        if http._received_goaway_id != sid + 4:
            raise ValueError("incorrect exclusive GOAWAY stream cutoff")
        send_lower_headers()
        if (await server.stderr.readline()).strip() != DISPATCH:
            raise ValueError("the already allocated lower stream was not admitted")
        release.touch()

    async def scenario():
        await check_http3(port, work / "ca.pem", drain_release=release_after_goaway)
        for _ in range(2):
            if (await server.stderr.readline()).strip() != OUTCOME:
                raise ValueError("missing completed report outcome")
        status = await server.wait()
        # MoonBit may preserve the original termination status after cleanup.
        if status not in (0, -signal.SIGTERM):
            raise ValueError(f"unexpected server exit status: {status}")

    try:
        await asyncio.wait_for(scenario(), timeout=6)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as rebound:
            rebound.bind((HOST, port))
    finally:
        if server.returncode is None:
            server.kill()
            await server.wait()


def main():
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-drain-") as tmp:
        work = Path(tmp) / "fixture"
        prepare(work)
        asyncio.run(check(binary, work, library))
    print("verified H3 GOAWAY cutoff and two out-of-order admitted reports, bounded exit and UDP release")


if __name__ == "__main__":
    main()
