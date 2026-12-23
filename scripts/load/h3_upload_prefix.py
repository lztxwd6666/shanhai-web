#!/usr/bin/env python3
"""Verify an owned H3 handler consumes a form prefix before the client sends FIN."""

import asyncio
import os
from pathlib import Path
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3, free_udp_port

PREFIX_MARK = b"h3 upload proof consumed prefix"
OUTCOME = b"h3 outcome completed POST /catalog/upload-proof 200"
MULTIPART_MARK = b"h3 upload proof decoded multipart title"
MULTIPART_OUTCOME = b"h3 outcome completed POST /catalog/streamed-attachment-preview 200"


async def run(binary, work, library):
    port = free_udp_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_UPLOAD_PROOF="1")
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
    )

    observed = []

    async def require_line(expected):
        for _ in range(12):
            line = await server.stderr.readline()
            if not line:
                break
            observed.append(line.strip())
            if line.strip() == expected:
                return
        raise ValueError(f"did not observe {expected!r}")

    async def scenario():
        await check_http3(
            port, work / "ca.pem",
            upload_barrier=lambda: require_line(PREFIX_MARK),
            upload_receipt_observer=lambda: require_line(OUTCOME),
            multipart_barrier=lambda stage: require_line(
                MULTIPART_MARK if stage == "title" else MULTIPART_OUTCOME
            ),
        )

    try:
        await asyncio.wait_for(scenario(), timeout=8)
    finally:
        if server.returncode is None:
            server.terminate()
            try:
                await asyncio.wait_for(server.wait(), timeout=3)
            except asyncio.TimeoutError:
                server.kill()
                await server.wait()
                raise RuntimeError("owned HTTP/3 example did not stop")
    observed.extend((await server.stderr.read(16384)).splitlines())
    observations = [line for line in observed if line.startswith((b"h3 outcome ", b"h3 upload proof "))]
    if observations != [
        PREFIX_MARK, OUTCOME, PREFIX_MARK, OUTCOME,
        MULTIPART_MARK, MULTIPART_OUTCOME,
        b"h3 outcome completed POST /catalog/import-decision 200",
        b"h3 outcome completed GET / 200",
    ]:
        raise ValueError(f"unexpected HTTP/3 upload observations: {observations!r}")



def main():
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-upload-prefix-") as tmp:
        work = Path(tmp) / "fixture"
        prepare(work)
        asyncio.run(run(binary, work, library))
    print("verified pre-FIN reads with and without Content-Length, decoded multipart title before attachment, natural stop, and same-session GET")


if __name__ == "__main__":
    main()
