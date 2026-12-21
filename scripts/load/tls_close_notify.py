#!/usr/bin/env python3
"""Require orderly TLS EOF after an authenticated HTTP/1.1 response on loopback."""

import argparse
from http.client import HTTPResponse
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile

from tls_reload_h2_session import accepts_loopback, stop, wait_until
from tls_verified_loopback import loopback_port, make_client_fixtures, make_fixtures


def verify_client(work, port, version):
    context = ssl.create_default_context(cafile=str(work / "trusted.pem"))
    context.load_cert_chain(work / "member.pem", work / "member.key")
    context.minimum_version = context.maximum_version = version
    context.set_alpn_protocols(["http/1.1"])
    with socket.create_connection(("127.0.0.1", port), timeout=3) as raw:
        with context.wrap_socket(
            raw, server_hostname="fixture.test", suppress_ragged_eofs=False,
        ) as peer:
            assert peer.version() == version.name.replace("TLSv1_", "TLSv1."), peer.version()
            assert peer.selected_alpn_protocol() == "http/1.1"
            peer.sendall(b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: close\r\n\r\n")
            with HTTPResponse(peer) as response:
                response.begin()
                assert response.version == 11 and response.status == 200, response.status
                assert response.getheader("Content-Length") == "14"
                assert response.read(14) == b"hello over TLS"
                # With ragged EOF suppression off, a bare transport EOF raises
                # instead of returning the empty TLS read we require here.
                assert peer.recv(1) == b"", "unexpected data after the response"
            print(f"{peer.version()} mTLS HTTP/1.1: complete response and orderly TLS EOF")


def verify(binary, work):
    make_fixtures(work)
    make_client_fixtures(work)
    port = loopback_port()
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port),
               SHANHAI_MTLS_CA=str(work / "other.pem"), SHANHAI_TLS_REPORT_PROVIDER="1")
    log = work / "listener.log"
    with log.open("wb") as diagnostics:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), server)
            for version in (ssl.TLSVersion.TLSv1_2, ssl.TLSVersion.TLSv1_3):
                verify_client(work, port, version)
            provider = next(line for line in log.read_text().splitlines()
                            if line.startswith("Shanhai TLS adapter loaded: "))
            print(provider)
        finally:
            stop(server)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path(os.environ.get(
        "SHANHAI_HTTPS_BIN", "_build/https_example/native/release/build/examples/https/https.exe"
    )))
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-tls-close-") as folder:
        verify(binary, Path(folder))


if __name__ == "__main__":
    main()
