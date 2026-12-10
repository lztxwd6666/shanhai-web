#!/usr/bin/env python3
"""TLS SNI: one port, one certificate per host name.

Proves that the server presents the certificate of the name the client sent in
the TLS server-name extension, that a name it does not know keeps the default
certificate, and that both public TLS entry points stop the same way.

The peer certificate is compared by the SHA-256 of its DER, the way a client
sees it: `ssl.getpeercert(binary_form=True)` against the DER inside the PEM
file, never the hash of the file's bytes.
"""
import hashlib
import os
import signal
import socket
import ssl
import subprocess
import sys
import time

BIN = "_build/vhost_example/native/release/build/examples/vhost/vhost.exe"
DEFAULT_CERT = "server/tls/test_fixtures/cert.pem"
ALT_CERT = "server/tls/test_fixtures/alt_cert.pem"
ALT_KEY = "server/tls/test_fixtures/alt_key.pem"


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def wait(port):
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
            return
        except OSError:
            time.sleep(0.05)
    raise SystemExit("server did not start")


def der_digest(path):
    with open(path) as handle:
        der = ssl.PEM_cert_to_DER_cert(handle.read())
    return hashlib.sha256(der).hexdigest()


def client_context(alpn=True):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    if alpn:
        ctx.set_alpn_protocols(["h2", "http/1.1"])
    return ctx


def handshake(port, server_hostname):
    """The certificate and the ALPN protocol the server chose."""
    raw = socket.create_connection(("127.0.0.1", port), timeout=5)
    sock = client_context().wrap_socket(raw, server_hostname=server_hostname)
    try:
        digest = hashlib.sha256(sock.getpeercert(binary_form=True)).hexdigest()
        return digest, sock.selected_alpn_protocol()
    finally:
        sock.close()


def slow_request(port, server):
    """Ask for the slow route, stop the server mid-response, read the rest.

    The body is returned without the head, so two runs can be compared: the
    head carries a date that changes between them.
    """
    raw = socket.create_connection(("127.0.0.1", port), timeout=5)
    # No ALPN offer: the slow route is a plain HTTP/1.1 response.
    sock = client_context(alpn=False).wrap_socket(raw, server_hostname="localhost")
    sock.sendall(
        b"GET /slow HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
    )
    data = b""
    while b"started" not in data:
        try:
            chunk = sock.recv(1024)
        except (ssl.SSLError, OSError):
            break
        if not chunk:
            break
        data += chunk
    # The server is asked to stop while the response is still open.
    server.send_signal(signal.SIGTERM)
    try:
        while True:
            chunk = sock.recv(1024)
            if not chunk:
                break
            data += chunk
    except (ssl.SSLError, OSError):
        pass
    sock.close()
    head, _, body = data.partition(b"\r\n\r\n")
    return body


def start(port, mode):
    env = dict(
        os.environ,
        VHOST_MODE=mode,
        VHOST_PORT=str(port),
        VHOST_HOST="127.0.0.1",
        VHOST_CERT=DEFAULT_CERT,
        VHOST_KEY="server/tls/test_fixtures/key.pem",
        VHOST_ALT_CERT=ALT_CERT,
        VHOST_ALT_KEY=ALT_KEY,
        VHOST_ALT_HOST="alt.localhost",
    )
    server = subprocess.Popen([BIN], env=env, stdout=subprocess.DEVNULL)
    wait(port)
    return server


def check_certificates(port):
    """The certificate of the name the client sent, and the default one."""
    failures = []
    default_digest = der_digest(DEFAULT_CERT)
    alt_digest = der_digest(ALT_CERT)
    cases = [
        ("alt.localhost", alt_digest),
        # The name is matched with the case folded and one trailing dot
        # ignored, the same way the framework's host guard matches it.
        ("ALT.LOCALHOST", alt_digest),
        ("alt.localhost.", alt_digest),
        ("unknown.localhost", default_digest),
        (None, default_digest),
    ]
    for server_hostname, expected in cases:
        digest, alpn = handshake(port, server_hostname)
        label = server_hostname or "<no sni>"
        print(f"{label}: alpn={alpn} certificate={'alt' if digest == alt_digest else 'default'}")
        if digest != expected:
            failures.append(f"{label}: wrong certificate")
        # The child context replaces the parent's, and it still offers h2.
        if alpn != "h2":
            failures.append(f"{label}: alpn is {alpn!r}, expected 'h2'")
    return failures


def check_shutdown():
    """Both TLS entry points stop the same way.

    The two public entry points share one serve body, so the same request
    against the same deployment has to produce the same answer. What happens
    to a streaming response that is still open when the server stops is the
    graceful dimension's business: once the drain lands, the producer is
    cancelled and the response is cut short. This check only pins that the
    two entry points agree.
    """
    failures = []
    bodies = {}
    for mode in ("default", "context"):
        port = free_port()
        server = start(port, mode)
        try:
            body = slow_request(port, server)
        finally:
            server.kill()
            server.wait(timeout=5)
        if b"started" not in body:
            failures.append(f"{mode}: the response did not start")
        print(f"{mode}: body={body!r}")
        bodies[mode] = body
    if bodies["default"] != bodies["context"]:
        failures.append("the two TLS entry points do not behave the same")
    return failures


def main():
    port = free_port()
    server = start(port, "context")
    failures = []
    try:
        failures += check_certificates(port)
    finally:
        server.kill()
        server.wait(timeout=5)
    failures += check_shutdown()
    if failures:
        for failure in failures:
            print(f"FAIL: {failure}")
        raise SystemExit(1)
    print("tls sni: ok")


if __name__ == "__main__":
    main()
