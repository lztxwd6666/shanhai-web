#!/usr/bin/env python3
"""Verify distinct trusted names route to separate apps on one owned H3 listener."""

import argparse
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--body-limit", action="store_true",
                        help="check ordinary 64/65-byte streamed uploads and catalog readback")
    args = parser.parse_args()
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-hosts-") as tmp:
        work = Path(tmp) / "fixture"
        prepare(work, alt_localhost=True)
        port = free_udp_port()
        env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
        env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
                   SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_HOST_PROOF="1")
        stderr = subprocess.PIPE if args.body_limit else None
        with subprocess.Popen([binary], cwd=work, env=env, stderr=stderr) as server:
            try:
                check = (
                    check_http3(port, work / "ca.pem", server_name="books.catalog.localhost",
                                host_label=b"catalog", host_limit_only=True)
                    if args.body_limit else visit(port, work / "ca.pem")
                )
                asyncio.run(asyncio.wait_for(check, timeout=8))
            finally:
                if server.poll() is None:
                    server.terminate()
                    try:
                        server.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        server.kill()
                        server.wait(timeout=3)
                        raise RuntimeError("owned HTTP/3 listener did not stop")
            if args.body_limit:
                records = [line for line in server.stderr.read(8192).splitlines()
                           if line.startswith(b"h3 outcome ")]
                expected = [
                    b"h3 outcome completed GET /catalog 200",
                    b"h3 outcome completed POST /catalog 200",
                    b"h3 outcome body_too_large POST /catalog 413",
                    b"h3 outcome completed GET /catalog 200",
                ]
                if records != expected:
                    raise ValueError(f"unexpected request outcomes: {records!r}")
                print("H3 request observer: one 413 body_too_large and three completed 200s")


if __name__ == "__main__":
    main()
