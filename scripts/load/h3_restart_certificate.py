#!/usr/bin/env python3
"""Verify a replacement certificate after an owned HTTP/3 listener restart."""

import os
from pathlib import Path
import re
import signal
import ssl
import subprocess
import sys
import tempfile

from h3_smoke import HOST, SERVER_NAME, TIMEOUT, free_udp_port, make_fixtures


BINARY = Path("_build/h3_example/native/release/build/examples/h3/h3.exe")


def prepare(work, *, alt_localhost=False):
    work.mkdir()
    make_fixtures(work, alt_localhost=alt_localhost)
    cert_dir = work / "server/tls/test_fixtures"
    cert_dir.mkdir(parents=True)
    (work / "server.pem").replace(cert_dir / "cert.pem")
    (work / "server.key").replace(cert_dir / "key.pem")
    return ssl.PEM_cert_to_DER_cert((cert_dir / "cert.pem").read_text())


def verify(work, port, expected_leaf):
    body_file = work / "response"
    result = subprocess.run(
        ["curl", "-q", "--silent", "--show-error", "--http3-only",
         "--noproxy", "*", "--resolve", f"{SERVER_NAME}:{port}:{HOST}",
         "--cacert", str(work / "ca.pem"), "--max-time", str(TIMEOUT),
         "--output", str(body_file), "--write-out", "%{http_version} %{response_code}\n%{certs}",
         f"https://{SERVER_NAME}:{port}/"],
        capture_output=True, timeout=TIMEOUT + 1, check=True,
    )
    status, _, certificates = result.stdout.partition(b"\n")
    if status != b"3 200" or body_file.read_bytes() != b"hello over h3":
        raise ValueError(f"expected exact HTTP/3 GET response, got {status!r}")
    pem = re.search(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----",
                    certificates, re.DOTALL)
    if pem is None or ssl.PEM_cert_to_DER_cert(pem[0].decode("ascii")) != expected_leaf:
        raise ValueError("curl did not report the expected HTTP/3 leaf certificate")


def verify_listener(binary, work, env, port, expected_leaf):
    with (work / "listener.log").open("wb") as log:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=log)
        try:
            verify(work, port, expected_leaf)
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=4)
                    raise RuntimeError("HTTP/3 listener did not stop after SIGTERM")
    observed = (work / "listener.log").read_text()
    if server.returncode not in (0, -signal.SIGTERM):
        raise RuntimeError(f"unexpected listener exit {server.returncode}: {observed}")
    if "h3 outcome completed GET / 200" not in observed.splitlines():
        raise RuntimeError(f"missing listener outcome: {observed}")


def main():
    configured_library = os.environ.get("SHANHAI_QUICHE_LIB")
    if not configured_library:
        raise SystemExit("SHANHAI_QUICHE_LIB must identify the installed libquiche")
    library = Path(configured_library)
    if library.is_file() or "/" in configured_library:
        configured_library = str(library.resolve(strict=True))
    binary = BINARY.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-restart-") as temp:
        first, second = (Path(temp) / name for name in ("before", "after"))
        first_leaf, second_leaf = prepare(first), prepare(second)
        if first_leaf == second_leaf:
            raise ValueError("restart fixture requires two different certificates")
        port = free_udp_port()
        env = {name: value for name, value in os.environ.items()
               if not name.startswith("SHANHAI_")}
        env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
                   SHANHAI_QUICHE_LIB=configured_library, SHANHAI_MAX_CONNECTIONS="1")
        verify_listener(binary, first, env, port, first_leaf)
        verify_listener(binary, second, env, port, second_leaf)
    print("HTTP/3 restart: new leaf and exact GET verified on the same UDP port")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.decode(errors="replace"), file=sys.stderr, end="")
        raise SystemExit(f"HTTP/3 restart verification failed: {error}") from error
