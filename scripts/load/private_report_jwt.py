#!/usr/bin/env python3
"""Positive HS256 and role-policy interop over verified owned-loopback HTTPS."""

import argparse
import base64
import hmac
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess
import tempfile
import time

from client_default_loopback import make_fixtures


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def fixture_token(secret):
    header = {"alg": "HS256", "typ": "JWT"}
    claims = {
        "iss": "shanhai-report-fixture",
        "aud": ["catalog-reports"],
        "sub": "staff-b",
        # The fixture clock is exactly 100. A fractional NumericDate is
        # in seconds: truncating exp would wrongly expire this valid token.
        "iat": 100,
        "nbf": 100,
        "exp": 100.25,
    }
    parts = b".".join(b64url(json.dumps(obj).encode("utf-8")) for obj in (header, claims))
    signature = hmac.digest(secret.encode("ascii"), parts, "sha256")
    return (parts + b"." + b64url(signature)).decode("ascii")


def check_report(port, root, token, process):
    ctx = ssl.create_default_context(cafile=str(root))
    ctx.set_alpn_protocols(["http/1.1"])
    deadline = time.monotonic() + 5
    while True:
        if process.poll() is not None:
            raise RuntimeError("private report fixture exited before serving")
        connection = http.client.HTTPSConnection("localhost", port, context=ctx, timeout=2)
        try:
            connection.connect()
        except ConnectionRefusedError:
            connection.close()
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.05)
            continue
        break
    try:
        assert connection.sock.selected_alpn_protocol() == "http/1.1"
        connection.request("GET", "/reports/today", headers={"Authorization": "Bearer " + token})
        with connection.getresponse() as response:
            assert response.status == 200
            assert response.headers.get_all("Cache-Control") == ["no-store"]
            assert response.headers.get_all("Content-Type") == ["text/html; charset=utf-8"]
            assert response.read(256) == b"<main><h1>Today for Reader B &amp; Co</h1></main>"
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="shanhai-jwt-report-") as directory:
        work = Path(directory)
        make_fixtures(work)
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        secret = secrets.token_hex(32)
        env = {
            **os.environ,
            "SHANHAI_REPORT_JWT_PROOF": "1",
            "SHANHAI_REPORT_JWT_SECRET": secret,
            "SHANHAI_REPORT_JWT_CERT": str(work / "server.pem"),
            "SHANHAI_REPORT_JWT_KEY": str(work / "server.key"),
            "SHANHAI_REPORT_JWT_PORT": str(port),
        }
        with subprocess.Popen([str(args.binary.resolve())], env=env) as process:
            try:
                check_report(port, work / "ca.pem", fixture_token(secret), process)
            finally:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=3)
                    raise RuntimeError("private report fixture did not stop")
    print("Verified HTTPS/1.1 HS256 report: app role, escaped HTML and no-store")


if __name__ == "__main__":
    main()
