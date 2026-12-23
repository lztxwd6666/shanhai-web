#!/usr/bin/env python3
"""TLS SNI: one port, one certificate per host name.

Proves that the server presents the certificate of the name the client sent in
the TLS server-name extension, that a name it does not know keeps the default
certificate, and that both public TLS entry points stop the same way.

The peer certificate is compared by the SHA-256 of its DER, the way a client
sees it: `ssl.getpeercert(binary_form=True)` against the DER inside the PEM
file, never the hash of the file's bytes.
"""
import argparse
import hashlib
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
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


def start(port, mode, **paths):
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
    env.update(paths)
    server = subprocess.Popen([BIN], env=env, stdout=subprocess.DEVNULL)
    try:
        wait(port)
        return server
    except BaseException:
        server.kill()
        server.wait(timeout=5)
        raise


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


def check_alpn(port):
    # No ALPN is different from an ALPN offer with no common protocol
    # (RFC 7301 §3.2). The former still permits a legacy HTTP/1.1 client.
    failures = []
    for host in ("localhost", "alt.localhost"):
        for offer, expected in (([], None), (["http/1.1"], "http/1.1"), (["h3"], "reject")):
            ctx = client_context(alpn=False)
            if offer:
                ctx.set_alpn_protocols(offer)
            with socket.create_connection(("127.0.0.1", port), timeout=5) as raw:
                try:
                    with ctx.wrap_socket(raw, server_hostname=host) as tls:
                        selected = tls.selected_alpn_protocol()
                except ssl.SSLError as exc:
                    detail = f"{exc.reason} {exc}".replace("_", " ").lower()
                    if expected != "reject" or "no application protocol" not in detail:
                        raise
                    selected = "reject"
            if selected != expected:
                failures.append(f"{host}: ALPN {offer} selected {selected}, expected {expected}")
    return failures


def issue_chain(work):
    # The client trusts only the root. The two leaves have distinct issuers,
    # so each handshake must receive its own intermediate.
    def openssl(*args):
        subprocess.run(["openssl", *args], cwd=work, check=True, capture_output=True, timeout=15)

    def request(name, *options):
        openssl("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                "-nodes", "-subj", f"/CN={name}", "-keyout", f"{name}.key", *options)

    request("root", "-x509", "-days", "2", "-out", "root.pem",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    issuers = {
        "issuer-default": "root",
        "issuer-alt": "root",
        "localhost": "issuer-default",
        "alt.localhost": "issuer-alt",
    }
    for serial, (name, issuer) in enumerate(issuers.items(), start=1):
        request(name, "-out", f"{name}.csr")
        extensions = (
            "basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign"
            if issuer == "root" else
            f"basicConstraints=critical,CA:FALSE\nsubjectAltName=DNS:{name}\n"
            "keyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth"
        )
        (work / "cert.ext").write_text(
            extensions + "\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always\n"
        )
        openssl("x509", "-req", "-days", "2", "-in", f"{name}.csr",
                "-CA", f"{issuer}.pem", "-CAkey", f"{issuer}.key",
                "-set_serial", str(serial), "-extfile", "cert.ext", "-out", f"{name}.pem")
        if issuer != "root":
            (work / f"{name}.chain").write_bytes(
                (work / f"{name}.pem").read_bytes() + (work / f"{issuer}.pem").read_bytes()
            )


def chain_response(host, host_router):
    prefix = "host-router=" if host_router and host == "alt.localhost" else "host="
    return (prefix + host).encode("ascii")


def check_chain_protocols(port, work, *, host_router=False):
    """Use installed curl to verify all host/protocol pairs on this listener."""
    failures = []
    empty_cas = work / "empty-cas"
    empty_cas.mkdir()
    output = work / "curl-response"
    cases = [
        ("localhost", "/", 200, chain_response("localhost", host_router)),
        ("alt.localhost", "/", 200, chain_response("alt.localhost", host_router)),
        ("localhost", "/alt/", 404, None),
        ("alt.localhost", "/alt/", 404 if host_router else 200,
         None if host_router else b"alt host"),
    ]
    for host, path, status, body in cases:
        for flag, version in (("--http1.1", "1.1"), ("--http2", "2")):
            result = subprocess.run(
                [
                    "curl", "--disable", "--noproxy", "*", "--silent",
                    "--show-error", "--proto", "=https", "--max-time", "5", flag,
                    "--cacert", str(work / "root.pem"), "--capath", str(empty_cas),
                    "--resolve", f"{host}:{port}:127.0.0.1", "--output", str(output),
                    "--write-out", "%{http_version} %{http_code}", f"https://{host}:{port}{path}",
                ],
                capture_output=True, text=True, timeout=7,
            )
            label = f"{host}{path} HTTP/{version}"
            if result.returncode != 0:
                failures.append(f"{label}: {result.stderr.strip()}")
            elif result.stdout != f"{version} {status}":
                failures.append(f"{label}: expected {status}, got {result.stdout}")
            elif body is not None and output.read_bytes() != body:
                failures.append(f"{label}: unexpected response body")
            else:
                print(f"{label}: verified {status}")
    return failures


def check_h2_preference(port, work):
    peer = Path(__file__).with_name("tls_h2_preference.mjs")
    for host in ("localhost", "alt.localhost"):
        subprocess.run(
            ["node", str(peer), str(port), host, str(work / "root.pem"),
             chain_response(host, False).decode("ascii")],
            check=True, timeout=7,
        )


def check_chains(*, with_h2=False, host_router=False, prefer_h2=False):
    failures = []
    with tempfile.TemporaryDirectory(prefix="shanhai-sni-") as folder:
        work = Path(folder)
        issue_chain(work)
        port = free_port()
        server = start(
            port, "host-router" if host_router else "context", VHOST_CERT=work / "localhost.chain",
            VHOST_KEY=work / "localhost.key", VHOST_ALT_CERT=work / "alt.localhost.chain",
            VHOST_ALT_KEY=work / "alt.localhost.key",
        )
        try:
            for host in ("localhost", "alt.localhost"):
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                ctx.hostname_checks_common_name = False
                ctx.load_verify_locations(cafile=work / "root.pem")
                ctx.set_alpn_protocols(["http/1.1"])
                with socket.create_connection(("127.0.0.1", port), timeout=5) as raw:
                    try:
                        with ctx.wrap_socket(
                            raw, server_hostname=host, suppress_ragged_eofs=False
                        ) as tls:
                            digest = hashlib.sha256(tls.getpeercert(binary_form=True)).hexdigest()
                            if digest != der_digest(work / f"{host}.pem"):
                                failures.append(f"{host}: unexpected peer leaf")
                            if tls.selected_alpn_protocol() != "http/1.1":
                                failures.append(f"{host}: did not select HTTP/1.1")
                            tls.sendall(
                                f"GET / HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode("ascii")
                            )
                            response = bytearray()
                            while chunk := tls.recv(4096):
                                response.extend(chunk)
                            head, _, body = response.partition(b"\r\n\r\n")
                            if not head.startswith(b"HTTP/1.1 200 ") or body != chain_response(host, host_router):
                                failures.append(f"{host}: expected HTTPS 200 with the matching host body")
                            print(f"{host}: distinct intermediate verified over {tls.version()}")
                    except ssl.SSLCertVerificationError as exc:
                        failures.append(f"{host}: {exc.verify_message}")
            if prefer_h2:
                check_h2_preference(port, work)
            if with_h2:
                failures += check_chain_protocols(port, work, host_router=host_router)
        finally:
            server.kill()
            server.wait(timeout=5)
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


def check_wildcard_matrix():
    from client_default_loopback import make_fixtures

    peer = Path(__file__).with_name("tls_h2_preference.mjs")
    with tempfile.TemporaryDirectory(prefix="shanhai-tls-wildcard-") as folder:
        work = Path(folder)
        make_fixtures(work, alt_localhost=True)
        port = free_port()
        server = start(port, "wildcard-proof", VHOST_CERT=str(work / "server.pem"),
                       VHOST_KEY=str(work / "server.key"))
        try:
            for name, app in (("books.catalog.localhost", "catalog"),
                              ("staff.catalog.localhost", "staff")):
                for protocol in ("http/1.1", "h2"):
                    subprocess.run(
                         ["node", str(peer), str(port), name, str(work / "ca.pem"), app, protocol,
                         "HTTP/2" if protocol == "h2" else "HTTP/1.1"],
                        check=True, timeout=7,
                    )
        finally:
            server.terminate()
            try:
                server.wait(timeout=4)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=4)
                raise RuntimeError("owned TLS wildcard listener did not stop")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--chains-only", action="store_true", help="run only verified chain exchanges")
    modes.add_argument(
        "--chains-with-h2", action="store_true",
        help="run verified chain exchanges and a curl HTTP/1.1 and HTTP/2 matrix",
    )
    modes.add_argument(
        "--host-router-matrix", action="store_true",
        help="verify the public host-routing TLS entry point over HTTP/1.1 and HTTP/2",
    )
    modes.add_argument(
        "--h2-preference", action="store_true",
        help="verify both SNI chains and h2 selection with a Node HTTP/1.1-first offer",
    )
    modes.add_argument("--wildcard-matrix", action="store_true",
                       help="verify wildcard and exact precedence across owned HTTPS/1.1 and HTTPS/2")
    args = parser.parse_args()
    if args.wildcard_matrix:
        check_wildcard_matrix()
        return
    default = not any((args.chains_only, args.chains_with_h2, args.host_router_matrix,
                       args.h2_preference))
    failures = []
    if default:
        port = free_port()
        server = start(port, "context")
        try:
            failures += check_certificates(port)
            failures += check_alpn(port)
        finally:
            server.kill()
            server.wait(timeout=5)
    failures += check_chains(
        with_h2=args.chains_with_h2 or args.host_router_matrix,
        host_router=args.host_router_matrix,
        prefer_h2=args.h2_preference,
    )
    if default:
        failures += check_shutdown()
    if failures:
        for failure in failures:
            print(f"FAIL: {failure}")
        raise SystemExit(1)
    print("tls sni: ok")


if __name__ == "__main__":
    main()
