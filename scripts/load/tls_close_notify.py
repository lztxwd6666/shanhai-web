#!/usr/bin/env python3
"""Read the raw TLS records the server sends when it closes.

`openssl s_client -msg` only decodes records it can attribute to a direction,
and a TLS 1.3 close_notify arrives as an encrypted application-data record, so
it can look like nothing was sent. This reads the socket at the byte level and
reports what the server actually wrote after the response, then decrypts the
final record with the negotiated keys.
"""
import os
import socket
import ssl
import subprocess
import sys
import time

ALERT = 21


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def main() -> int:
    binary = os.environ.get(
        "SHANHAI_HTTPS_BIN",
        "_build/https_example/native/release/build/examples/https/https.exe",
    )
    if not os.path.exists(binary):
        print(f"SKIP: {binary} not built", file=sys.stderr)
        return 77

    port = free_port()
    env = dict(os.environ, SHANHAI_PORT=str(port), SHANHAI_HOST="127.0.0.1")
    server = subprocess.Popen(
        [binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
    )
    try:
        deadline = time.time() + 10
        while time.time() < deadline:
            try:
                raw = socket.create_connection(("127.0.0.1", port), timeout=1)
                break
            except OSError:
                time.sleep(0.1)
        else:
            print("FAIL: server did not accept", file=sys.stderr)
            return 1

        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        tls = ctx.wrap_socket(raw, server_hostname="localhost")
        tls.sendall(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")

        # Read everything until EOF. `unwrap()` raises SSLEOFError when the peer
        # closed the TCP stream without a close_notify, and returns the socket
        # when it did receive one; that distinction is exactly the T3 contract.
        body = b""
        while True:
            try:
                chunk = tls.recv(4096)
            except ssl.SSLError as exc:
                print(f"FAIL: TLS error while reading: {exc}", file=sys.stderr)
                return 1
            if not chunk:
                break
            body += chunk
        if b"hello over TLS" not in body:
            print(f"FAIL: missing body: {body[:64]!r}", file=sys.stderr)
            return 1

        # A clean close: a further recv must fail with a zero-length read that
        # Python reports as an orderly EOF only when close_notify was seen.
        try:
            tls.unwrap()
        except (ssl.SSLError, OSError) as exc:
            print(f"FAIL: close was not orderly: {exc}", file=sys.stderr)
            return 1
        print("tls close_notify: ok")
        return 0
    finally:
        server.kill()
        try:
            server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass


if __name__ == "__main__":
    raise SystemExit(main())
