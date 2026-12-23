#!/usr/bin/env python3
"""Verify complete bounded streamed forms on an owned HTTP/3 example."""

import argparse
import asyncio
import os
from pathlib import Path
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3, free_udp_port

OUTCOME = b"h3 outcome completed POST /catalog/streamed-comparison 200"


async def verify(binary, work, library, *, expect_continue=False):
    port = free_udp_port()
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port), SHANHAI_QUICHE_LIB=str(library))
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        await asyncio.wait_for(
            check_http3(port, work / "ca.pem", streamed_comparison_only=not expect_continue,
                        expect_continue_only=expect_continue),
            timeout=8,
        )
    finally:
        if server.returncode is None:
            server.terminate()
            try:
                await asyncio.wait_for(server.wait(), timeout=3)
            except asyncio.TimeoutError:
                server.kill()
                await server.wait()
                raise RuntimeError("owned HTTP/3 example did not stop")
    records = (await server.stderr.read(8192)).splitlines()
    expected = (
        [OUTCOME, OUTCOME, b"h3 outcome completed POST /echo 200"]
        if expect_continue else [OUTCOME, OUTCOME]
    )
    if [line for line in records if line.startswith(b"h3 outcome ")] != expected:
        raise ValueError("unexpected completed streamed comparison request outcomes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expect-continue", action="store_true",
                        help="verify a separate H3 100 before sending declared- or unknown-length forms")
    args = parser.parse_args()
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-owned-h3-form-") as directory:
        work = Path(directory) / "fixture"
        prepare(work)
        asyncio.run(verify(binary, work, library, expect_continue=args.expect_continue))
    if args.expect_continue:
        print("HTTP/3 uploads with and without Content-Length: separate 100 before DATA/FIN, exact final 200s")
    else:
        print("HTTP/3 streamed form: exact typed receipt with declared length and FIN-only framing")


if __name__ == "__main__":
    main()
