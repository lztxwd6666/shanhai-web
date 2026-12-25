#!/usr/bin/env python3
"""Verify ordinary configured proxy traffic on a single alternate localhost family."""
import collections
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
from urllib.parse import urlparse

from client_default_loopback import make_fixtures, wait_for_json

ROOT = Path(__file__).resolve().parents[2]


def main():
    resolved = socket.getaddrinfo("localhost", 0, type=socket.SOCK_STREAM)
    addresses = {family: address[0] for family, _, _, _, address in resolved}
    first_family = resolved[0][0]
    if addresses != {socket.AF_INET: "127.0.0.1", socket.AF_INET6: "::1"}:
        raise SystemExit("Both local loopback DNS families are required")
    alternate_family = socket.AF_INET if first_family == socket.AF_INET6 else socket.AF_INET6
    first_host, alternate_host = addresses[first_family], addresses[alternate_family]
    first_name = "ipv6" if first_family == socket.AF_INET6 else "ipv4"
    # Reserve the first family without a listener. The only reachable proxy
    # on this port belongs to this fixture, on the opposite loopback family.
    with socket.socket(first_family, socket.SOCK_STREAM) as reserved, tempfile.TemporaryDirectory() as folder:
        if first_family == socket.AF_INET6:
            reserved.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        reserved.bind((first_host, 0))
        port = reserved.getsockname()[1]
        temp = Path(folder)
        make_fixtures(temp)
        config = temp / "proxy.json"
        receipt_path = temp / "receipts.jsonl"
        process = subprocess.Popen([
            "node", str(ROOT / "scripts/load/proxy_auth_loopback.cjs"),
            str(temp / "server.key"), str(temp / "server.pem"), str(config),
            "ada", "s3:cret", alternate_host, str(port), str(receipt_path),
        ])
        try:
            info = wait_for_json(config, process, "owned alternate-family proxy")
            env = {**os.environ,
                   "SHANHAI_PROXY_DNS_URL": f"http://localhost:{port}",
                   "SHANHAI_PROXY_AUTH_PROXY": f"http://localhost:{port}",
                   "SHANHAI_PROXY_DNS_FIRST": first_name,
                   "SHANHAI_PROXY_AUTH_HTTP": info["httpOrigin"],
                   "SHANHAI_PROXY_AUTH_HTTPS": info["httpsOrigin"],
                   "SHANHAI_PROXY_AUTH_H2": info["h2Origin"],
                   "SHANHAI_PROXY_AUTH_CA": str(temp / "ca.pem")}
            print(f"localhost first {first_host}, owned proxy listening only on {alternate_host}:{port}", flush=True)
            for test_filter in (
                "configured proxy DNS alternate*",
                "Client send_upload streams through authenticated CONNECT on h1 and h2",
                "Client send_upload streams through an authenticated HTTP forward proxy",
                "trusted HTTP forward streaming POST exchange owns both phases",
            ):
                run = subprocess.run([
                    "moon", "test", "client", "--target", "native", "--frozen", "--deny-warn",
                    "--filter", test_filter,
                ], cwd=ROOT, env=env, check=False, timeout=180)
                if run.returncode:
                    return run.returncode
            receipts = [json.loads(line) for line in receipt_path.read_text().splitlines()]
            expected = collections.Counter({
                ("GET", info["httpOrigin"] + "/books"): 1,
                ("GET", info["httpOrigin"] + "/books?stream=1"): 1,
                ("CONNECT", urlparse(info["httpsOrigin"]).netloc): 3,
                ("CONNECT", urlparse(info["h2Origin"]).netloc): 3,
                ("PUT", info["httpOrigin"] + "/forward-upload?batch=7"): 1,
                ("POST", info["httpOrigin"] + "/exchange-report-forward?batch=7"): 1,
                ("GET", info["httpOrigin"] + "/exchange-report-forward/first"): 1,
                ("GET", info["httpOrigin"] + "/exchange-report-forward/release"): 1,
            })
            actual = collections.Counter((entry["method"], entry["target"]) for entry in receipts)
            if actual != expected or any(entry["remote"] != alternate_host for entry in receipts):
                raise SystemExit(f"Unexpected proxy receipts: {receipts}")
            print(f"Verified exact twelve proxy exchanges on {alternate_host}, no duplicate application requests")
            return 0
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
