#!/usr/bin/env python3
"""Verify an owned HTTP/3 form POST and repeatable comparison receipt GET."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.parse import parse_qsl, urlencode, urlsplit

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, SERVER_NAME, free_udp_port

PATH = "/catalog/comparison-receipt"
ITEMS = [("item", "Café + Maps"), ("item", "Tea & Paper")]


def verify(work, port):
    origin = f"https://{SERVER_NAME}:{port}"
    headers, body = (work / name for name in ("headers", "body"))
    curl = [
        "curl", "-q", "--silent", "--show-error", "--http3-only",
        "--noproxy", "*", "--resolve", f"{SERVER_NAME}:{port}:{HOST}",
        "--cacert", str(work / "ca.pem"), "--max-time", "4",
        "--dump-header", str(headers), "--output", str(body),
        "--write-out", "%{http_version} %{response_code}",
    ]

    def send(target, status, *options):
        result = subprocess.run(
            [*curl, *options, origin + target], check=True,
            capture_output=True, timeout=5,
        )
        if result.stdout != f"3 {status}".encode():
            raise ValueError(f"unexpected HTTP version/status: {result.stdout!r}")
        return body.read_bytes()

    if send(PATH, 303, "--data", urlencode(ITEMS)) != b"":
        raise ValueError("expected a bodyless form redirect")
    locations = [line.split(b":", 1)[1].strip().decode("ascii")
                 for line in headers.read_bytes().splitlines()
                 if line.lower().startswith(b"location:")]
    if len(locations) != 1:
        raise ValueError("expected a single comparison receipt Location")
    target = urlsplit(locations[0])
    if (target.scheme or target.netloc or target.fragment or target.path != PATH
            or parse_qsl(target.query, strict_parsing=True) != ITEMS):
        raise ValueError("Location did not preserve both ordered titles on the local route")
    # Build the target on the fixed owned origin; never blindly follow a URL.
    receipt = target.path + "?" + target.query
    expected = {"titles": [title for _, title in ITEMS]}
    if json.loads(send(receipt, 200)) != expected or json.loads(send(receipt, 200)) != expected:
        raise ValueError("GET and reload did not return the same ordered comparison")


def main():
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-receipt-") as temp:
        work = Path(temp) / "fixture"
        prepare(work)
        port = free_udp_port()
        env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
        env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
                   SHANHAI_QUICHE_LIB=str(library))
        with (work / "listener.log").open("wb") as log:
            with subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=log) as server:
                try:
                    verify(work, port)
                finally:
                    if server.poll() is None:
                        server.terminate()
                        try:
                            server.wait(timeout=4)
                        except subprocess.TimeoutExpired:
                            server.kill()
                            server.wait(timeout=4)
                            raise RuntimeError("HTTP/3 listener did not stop")
        records = [line for line in (work / "listener.log").read_text().splitlines()
                   if line.startswith("h3 outcome ")]
        if records != [
            f"h3 outcome completed POST {PATH} 303",
            f"h3 outcome completed GET {PATH} 200",
            f"h3 outcome completed GET {PATH} 200",
        ]:
            raise ValueError(f"unexpected HTTP/3 method/path outcomes: {records!r}")
    print("verified HTTP/3 form receipt: one bodyless POST 303, followed by two GET 200s")


if __name__ == "__main__":
    main()
