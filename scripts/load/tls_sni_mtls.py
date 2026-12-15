#!/usr/bin/env python3
"""Verify SNI certificate selection and mutual-TLS enforcement.

SNI: a context that has a certificate per name must answer each name with its
own certificate. Before, every client received the one default certificate, so
a second hostname's handshake failed.

mTLS: a context that requires a client certificate must serve a client
signed by the configured CA but not an anonymous client. Both probes use
the same virtual host and request.

Both checks drive a real `openssl s_client`, which is the independent client the
project already uses for TLS verification.
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def sh(cmd: str) -> None:
    subprocess.run(cmd, shell=True, check=True, capture_output=True)


def make_ca_and_cert(work: str, name: str) -> tuple[str, str]:
    """Create a CA and a server certificate for `name`, signed by it."""
    key = os.path.join(work, f"{name}.key")
    csr = os.path.join(work, f"{name}.csr")
    crt = os.path.join(work, f"{name}.crt")
    sh(f"openssl genrsa -out {key} 2048")
    sh(
        f"openssl req -new -key {key} -out {csr} "
        f"-subj '/CN={name}' -addext 'subjectAltName=DNS:{name}'"
    )
    sh(
        f"openssl x509 -req -in {csr} -CA {work}/ca.crt -CAkey {work}/ca.key "
        f"-CAcreateserial -out {crt} -days 2"
    )
    return crt, key


def main() -> int:
    if shutil.which("openssl") is None:
        print("SKIP: openssl not on PATH", file=sys.stderr)
        return 77

    work = tempfile.mkdtemp(prefix="shanhai-sni-")
    try:
        sh(f"openssl genrsa -out {work}/ca.key 2048")
        sh(
            f"openssl req -x509 -new -key {work}/ca.key -sha256 -days 2 "
            f"-out {work}/ca.crt -subj '/CN=shanhai test CA'"
        )
        cert_b, key_b = make_ca_and_cert(work, "beta.example")
        client_crt, client_key = make_ca_and_cert(work, "client.example")

        binary = os.environ.get("SHANHAI_HTTPS_BIN", "")
        if not binary or not os.path.exists(binary):
            print("SKIP: set SHANHAI_HTTPS_BIN to a built SNI/mTLS example",
                  file=sys.stderr)
            return 77

        port = free_port()
        env = dict(
            os.environ,
            SHANHAI_HOST="127.0.0.1",
            SHANHAI_PORT=str(port),
            SHANHAI_SNI_CERT=cert_b,
            SHANHAI_SNI_KEY=key_b,
            SHANHAI_SNI_NAME="beta.example",
            SHANHAI_MTLS_CA=f"{work}/ca.crt",
        )
        server = subprocess.Popen(
            [binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
        )
        try:
            deadline = time.time() + 10
            while time.time() < deadline:
                try:
                    socket.create_connection(("127.0.0.1", port), timeout=1).close()
                    break
                except OSError:
                    time.sleep(0.1)
            else:
                print("FAIL: server did not accept", file=sys.stderr)
                return 1

            # 1) SNI: ask for beta.example and check the served certificate.
            out = subprocess.run(
                f"echo | openssl s_client -connect 127.0.0.1:{port} "
                f"-servername beta.example 2>/dev/null "
                f"| openssl x509 -noout -subject",
                shell=True, capture_output=True, text=True, timeout=30,
            ).stdout
            if "beta.example" not in out:
                print(f"FAIL: SNI did not select beta's cert: {out!r}", file=sys.stderr)
                return 1
            print("sni selection: ok")

            # A positive control distinguishes enforcement from a broken
            # listener or a virtual host that never accepts any clients.
            request = "GET / HTTP/1.1\r\nHost: beta.example\r\nConnection: close\r\n\r\n"

            def get(*extra):
                return subprocess.run(
                    ["openssl", "s_client", "-connect", f"127.0.0.1:{port}",
                     "-servername", "beta.example", "-CAfile", f"{work}/ca.crt",
                     "-verify_return_error", "-quiet", *extra],
                    input=request, capture_output=True, text=True, timeout=10,
                )

            authenticated = get("-cert", client_crt, "-key", client_key)
            if not (authenticated.stdout.startswith("HTTP/1.1 200 ") and
                    authenticated.stdout.endswith("hello over TLS")):
                print("FAIL: authenticated client was not served", file=sys.stderr)
                return 1
            # TLS 1.3 may complete the client handshake before rejection.
            # Check application bytes, not just handshake completion.
            if get().stdout:
                print("FAIL: served a client with no certificate", file=sys.stderr)
                return 1
            print("mtls: authenticated client served, anonymous client rejected")
            return 0
        finally:
            server.kill()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
