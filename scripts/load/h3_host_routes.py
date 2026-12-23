#!/usr/bin/env python3
"""Verify distinct trusted names route to separate apps on one owned H3 listener."""

import asyncio
import os
from pathlib import Path
import subprocess
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3, free_udp_port


async def visit(port, ca):
    for name, label in (
        ("localhost", b"main"), ("alt.localhost", b"alternate"),
        ("books.catalog.localhost", b"catalog"), ("staff.catalog.localhost", b"staff"),
    ):
        await check_http3(port, ca, server_name=name, host_label=label)


def main():
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-hosts-") as tmp:
        work = Path(tmp) / "fixture"
        prepare(work, alt_localhost=True)
        port = free_udp_port()
        env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
        env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
                   SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_HOST_PROOF="1")
        with subprocess.Popen([binary], cwd=work, env=env) as server:
            try:
                asyncio.run(asyncio.wait_for(visit(port, work / "ca.pem"), timeout=8))
            finally:
                if server.poll() is None:
                    server.terminate()
                    try:
                        server.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        server.kill()
                        server.wait(timeout=3)
                        raise RuntimeError("owned HTTP/3 listener did not stop")


if __name__ == "__main__":
    main()
