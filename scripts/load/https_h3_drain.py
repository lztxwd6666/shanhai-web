#!/usr/bin/env python3
"""One ordinary verified report on each transport during combined shutdown."""

import argparse
import asyncio
import os
from pathlib import Path
import signal
import socket
import tempfile

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, check_http3


async def check(binary, work, library, *, hosts=False):
    release = work / "report-ready"
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_H3_DISCOVERY_DEMO="1",
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_SHUTDOWN_TIMEOUT_MS="4000",
               SHANHAI_H3_DRAIN_RELEASE=str(release))
    if hosts:
        env["SHANHAI_H3_COMBINED_HOSTS"] = "1"
    server = await asyncio.create_subprocess_exec(
        binary, cwd=work, env=env, stdout=asyncio.subprocess.DEVNULL,
        stderr=asyncio.subprocess.PIPE,
    )
    node = None
    matrix = None
    h3 = None
    try:
        key, _, actual = (await asyncio.wait_for(server.stderr.readline(), timeout=4)).strip().partition(b"=")
        if key != b"combined HTTPS/H3 ready port" or not actual.isdigit() or not 0 < int(actual) <= 65535:
            raise ValueError("missing combined listener readiness")
        port = int(actual)
        ca = work / "ca.pem"
        if hosts:
            matrix = await asyncio.create_subprocess_exec(
                "node", str(Path(__file__).with_name("https_h3_hosts.mjs").resolve()),
                str(port), str(ca),
            )
            if await asyncio.wait_for(matrix.wait(), 8) != 0:
                raise ValueError("combined HTTPS host matrix failed")
            for name, label, alt_svc in (
                ("localhost", b"main", []),
                ("alt.localhost", b"alternate", [b"clear"]),
                ("books.catalog.localhost", b"catalog", []),
                ("staff.catalog.localhost", b"staff", []),
            ):
                await asyncio.wait_for(check_http3(
                    port, ca, server_name=name, host_label=label, checked_host_alt_svc=alt_svc,
                ), 5)

        h2_args = ["staff.catalog.localhost", "staff report complete"] if hosts else []
        node = await asyncio.create_subprocess_exec(
            "node", str(Path(__file__).with_suffix(".mjs").resolve()), str(port), str(ca), *h2_args,
            stdout=asyncio.subprocess.PIPE,
        )
        h3_goaway = asyncio.Event()

        async def h3_release(http, sid):
            while http._received_goaway_id is None:
                await asyncio.sleep(0.01)
            if http._received_goaway_id != sid + 4:
                raise ValueError("incorrect exclusive H3 drain cutoff")
            h3_goaway.set()

        async def scenario():
            nonlocal h3
            h3_args = {"server_name": "books.catalog.localhost"} if hosts else {}
            h3 = asyncio.create_task(check_http3(port, ca, paired_drain_release=h3_release, **h3_args))
            dispatched = {(await server.stderr.readline()).strip() for _ in range(2)}
            expected = ({b"combined report dispatched HTTP/2 staff", b"combined report dispatched HTTP/3 catalog"}
                        if hosts else {b"combined report dispatched HTTP/2", b"combined report dispatched HTTP/3"})
            if dispatched != expected:
                raise ValueError(f"expected both owned reports before SIGTERM: {dispatched!r}")
            server.terminate()
            if (await node.stdout.readline()).strip() != b"verified combined H2 GOAWAY":
                raise ValueError("missing verified H2 GOAWAY")
            await h3_goaway.wait()
            release.touch()
            await h3
            if (await node.stdout.readline()).strip() != b"verified combined H2 report 200":
                raise ValueError("missing exact HTTPS/2 report")
            if await node.wait() != 0 or await server.wait() not in (0, -signal.SIGTERM):
                raise ValueError("combined listener did not finish its ordinary drain")
        await asyncio.wait_for(scenario(), timeout=8)
        with socket.socket() as tcp, socket.socket(type=socket.SOCK_DGRAM) as udp:
            tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            tcp.bind((HOST, port))
            udp.bind((HOST, port))
    finally:
        if h3 is not None and not h3.done():
            h3.cancel()
            await asyncio.gather(h3, return_exceptions=True)
        for process in (matrix, node, server):
            if process is not None and process.returncode is None:
                process.kill()
                await process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hosts", action="store_true", help="verify host routing, then drain exact and wildcard reports")
    args = parser.parse_args()
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-combined-drain-") as tmp:
        work = Path(tmp) / "fixture"
        prepare(work, alt_localhost=args.hosts)
        asyncio.run(check(binary, work, library, hosts=args.hosts))
    mode = "host-routed " if args.hosts else ""
    print(f"verified {mode}shared-port H2 and H3 GOAWAY, exact 200 responses, bounded exit and port release")


if __name__ == "__main__":
    main()
