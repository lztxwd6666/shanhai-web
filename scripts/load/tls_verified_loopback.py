#!/usr/bin/env python3
"""Verify the native HTTPS example on owned IPv4 loopback (Linux).

From the repository root:
    moon build --target native examples/https
    python3 -B scripts/load/tls_verified_loopback.py
    python3 -B scripts/load/tls_verified_loopback.py --provider-only
    python3 -B scripts/load/tls_verified_loopback.py --full-h2
    python3 -B scripts/load/tls_verified_loopback.py --mtls
    python3 -B scripts/load/tls_verified_loopback.py --mtls --live-reload
    python3 -B scripts/load/tls_verified_loopback.py --mtls --live-reload --reload-h2
    python3 -B scripts/load/tls_verified_loopback.py --mtls --full-h2
    python3 -B scripts/load/tls_verified_loopback.py --mtls --full-h2 --reuse-h2
    python3 -B scripts/load/tls_verified_loopback.py --restart-cert
    python3 -B scripts/load/tls_verified_loopback.py --tls12
    python3 -B scripts/load/tls_verified_loopback.py --tls12 --full-h2
    python3 -B scripts/load/tls_verified_loopback.py --tls12 --full-h2 --mtls

Requires Python 3, the installed openssl executable (for ephemeral fixtures),
and Linux procfs for the server's mapped-library diagnostic. Exercises one
server/runtime combination, not a release range. --full-h2 uses installed
curl to verify a full response; --mtls checks client authentication on a
separate HTTPS example listener. Combine the flags to verify a positive
HTTP/2 response on that mTLS listener. With --live-reload, every replacement
probe uses the trusted client certificate; --reload-h2 also checks pinned HTTP/2
responses before and after rotation. --restart-cert verifies certificate
replacement across two sequential listener processes. --tls12 pins one
verified HTTP/1.1 exchange to TLS 1.2.
"""

import argparse
import ctypes
import hashlib
import os
from pathlib import Path
import platform
import select
import socket
import ssl
import subprocess
import tempfile
import threading
import time


def openssl(work: Path, *args: str) -> None:
    subprocess.run(["openssl", *args], cwd=work, check=True, capture_output=True)


def make_fixtures(work: Path) -> None:
    (work / "server/tls/test_fixtures").mkdir(parents=True)

    for root in ("trusted", "other"):
        openssl(
            work, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-subj", f"/CN=Shanhai local {root} fixture CA",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign",
            "-keyout", f"{root}.key", "-out", f"{root}.pem",
        )
    issue_server_certificate(work)


def issue_server_certificate(work: Path, *, certdir: Path | None = None) -> None:
    if certdir is None:
        certdir = work / "server/tls/test_fixtures"
    openssl(
        work, "req", "-new", "-newkey", "rsa:2048", "-nodes",
        "-subj", "/CN=fixture.test", "-keyout", str(certdir / "key.pem"),
        "-out", "server.csr",
    )
    (work / "server.ext").write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\nsubjectAltName=DNS:fixture.test\n"
    )
    openssl(
        work, "x509", "-req", "-in", "server.csr", "-CA", "trusted.pem",
        "-CAkey", "trusted.key", "-CAcreateserial", "-days", "2",
        "-extfile", "server.ext", "-out", str(certdir / "cert.pem"),
    )


def issue_alt_certificate(work: Path, *, certdir: Path | None = None) -> None:
    if certdir is None:
        certdir = work / "server/tls/test_fixtures"
    openssl(
        work, "req", "-new", "-newkey", "rsa:2048", "-nodes",
        "-subj", "/CN=alt.fixture.test", "-keyout", str(certdir / "alt_key.pem"),
        "-out", "alt.csr",
    )
    (work / "alt.ext").write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\nsubjectAltName=DNS:alt.fixture.test\n"
    )
    openssl(
        work, "x509", "-req", "-in", "alt.csr", "-CA", "trusted.pem",
        "-CAkey", "trusted.key", "-days", "2",
        "-extfile", "alt.ext", "-out", str(certdir / "alt_cert.pem"),
    )


def make_client_fixtures(work: Path) -> None:
    (work / "client.ext").write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature\n"
        "extendedKeyUsage=clientAuth\n"
    )
    for name, issuer in [("member", "other"), ("nonmember", "trusted")]:
        subprocess.run(
            [
                "openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes",
                "-subj", f"/CN=Shanhai fixture {name}", "-keyout", f"{name}.key",
                "-out", f"{name}.csr",
            ],
            cwd=work, check=True, capture_output=True,
        )
        subprocess.run(
            [
                "openssl", "x509", "-req", "-in", f"{name}.csr",
                "-CA", f"{issuer}.pem", "-CAkey", f"{issuer}.key",
                "-CAcreateserial", "-days", "2", "-extfile", "client.ext",
                "-out", f"{name}.pem",
            ],
            cwd=work, check=True, capture_output=True,
        )


def loopback_port() -> int:
    with socket.socket() as reserving:
        reserving.bind(("127.0.0.1", 0))
        return reserving.getsockname()[1]


def read_adapter_release(stderr) -> str:
    marker = b"Shanhai TLS adapter loaded: "
    deadline = time.monotonic() + 2
    pending = b""
    remaining = 4096
    while remaining:
        wait = max(0, deadline - time.monotonic())
        if not select.select([stderr], [], [], wait)[0]:
            break
        data = os.read(stderr.fileno(), remaining)
        if not data:
            break
        remaining -= len(data)
        lines = (pending + data).split(b"\n")
        pending = lines.pop()
        for line in lines:
            if line.startswith(marker) and len(line) > len(marker):
                return line[len(marker):].decode("utf-8", errors="strict")
    raise AssertionError("listener did not report its loaded TLS adapter release")


def verify(
    binary: Path, work: Path, *, full_h2: bool, mtls: bool = False,
    tls12: bool = False, port: int | None = None, reuse_h2: bool = False,
    provider_only: bool = False,
) -> bytes | None:
    if port is None:
        port = loopback_port()

    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    if provider_only:
        env["SHANHAI_TLS_REPORT_PROVIDER"] = "1"
    if mtls:
        env["SHANHAI_MTLS_CA"] = str(work / "other.pem")
    with subprocess.Popen(
        [str(binary)], env=env, cwd=work,
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    ) as server:
        def connect():
            for _ in range(100):
                if server.poll() is not None:
                    raise RuntimeError(server.stderr.read().decode(errors="replace"))
                try:
                    return socket.create_connection(("127.0.0.1", port), timeout=2)
                except ConnectionRefusedError:
                    time.sleep(0.02)
            raise AssertionError("local TLS server did not become ready")

        def tls(ca, name="fixture.test", alpn="http/1.1", client=None, version=None):
            ctx = ssl.create_default_context(cafile=str(work / ca))
            ctx.hostname_checks_common_name = False
            ctx.set_alpn_protocols([alpn])
            if version is not None:
                ctx.minimum_version = version
                ctx.maximum_version = version
            if client is not None:
                ctx.load_cert_chain(str(work / f"{client}.pem"), str(work / f"{client}.key"))
            with_raw = connect()
            try:
                return ctx.wrap_socket(
                    with_raw, server_hostname=name, suppress_ragged_eofs=False
                )
            except BaseException:
                with_raw.close()
                raise

        def report_mapped_provider():
            maps = Path(f"/proc/{server.pid}/maps").read_text().splitlines()
            paths = {x.split()[-1] for x in maps if "/libssl.so." in x}
            assert len(paths) == 1, paths
            loaded = ctypes.CDLL(paths.pop()).OpenSSL_version
            loaded.argtypes = [ctypes.c_int]
            loaded.restype = ctypes.c_char_p
            release = loaded(0).decode()
            print("mapped server OpenSSL:", release)
            return release

        def get_http1(client=None, received=None, version=None):
            with tls("trusted.pem", client=client, version=version) as conn:
                assert conn.selected_alpn_protocol() == "http/1.1"
                conn.sendall(b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: close\r\n\r\n")
                response = received if received is not None else bytearray()
                while chunk := conn.recv(4096):
                    response.extend(chunk)
                return conn.version(), bytes(response)

        def get_http2(client=None, tls_version=None):
            output = work / "h2-response.txt"
            empty_ca_dir = work / "empty-cas"
            empty_ca_dir.mkdir(exist_ok=True)
            curl_version = subprocess.check_output(
                ["curl", "--disable", "--version"], text=True
            ).splitlines()[0]
            credential = [] if client is None else [
                "--cert", str(work / f"{client}.pem"),
                "--key", str(work / f"{client}.key"),
            ]
            pins = [] if tls_version is None else [
                f"--tlsv{tls_version}", "--tls-max", tls_version,
            ]
            reuse = client is not None and reuse_h2
            base_url = f"https://fixture.test:{port}"
            health = work / "h2-health.txt"
            transfers = ["--output", str(output), f"{base_url}/"]
            if reuse:
                transfers += ["--output", str(health), f"{base_url}/health"]
            write_out = "%{http_version} %{http_code} %{num_connects}\n" if reuse else "%{http_version} %{http_code}"
            exchange = subprocess.run(
                [
                    "curl", "--disable", "--noproxy", "*", "--silent",
                    "--show-error", "--http2", "--max-time", "5",
                    "--cacert", str(work / "trusted.pem"),
                    "--capath", str(empty_ca_dir),
                    *credential,
                    *pins,
                    "--resolve", f"fixture.test:{port}:127.0.0.1",
                    "--write-out", write_out,
                    *transfers,
                ],
                check=True, capture_output=True, text=True,
            )
            if reuse:
                assert exchange.stdout.splitlines() == ["2 200 1", "2 200 0"], exchange.stdout
                assert health.read_bytes() == b'{"ok":true}'
                print("verified mTLS h2 reuse: two distinct responses, one connection")
            else:
                assert exchange.stdout == "2 200", exchange.stdout
            assert output.read_bytes() == b"hello over TLS"
            mode = "mTLS h2" if client is not None else "full h2"
            if tls_version is not None:
                mode += f" with TLS {tls_version} pinned"
            print(f"verified {mode} response: HTTP/2 200, expected body ({curl_version})")

        def get_pinned_http2(client=None):
            for version in ("1.2", "1.3"):
                get_http2(client, tls_version=version)

        try:
            if provider_only:
                for pin, expected in ((ssl.TLSVersion.TLSv1_2, "TLSv1.2"),
                                      (ssl.TLSVersion.TLSv1_3, "TLSv1.3")):
                    protocol, response = get_http1(version=pin)
                    head, sep, body = response.partition(b"\r\n\r\n")
                    assert protocol == expected, protocol
                    assert head.splitlines()[0].startswith(b"HTTP/1.1 200 "), head
                    assert sep and body == b"hello over TLS", body
                    print(f"verified {expected} HTTP/1.1 200, expected body, clean TLS close")
                release = read_adapter_release(server.stderr)
                assert release == report_mapped_provider(), release
                print("running Shanhai TLS adapter:", release)
                return None
            if mtls:
                protocol, response = get_http1("member")
                assert response.startswith(b"HTTP/1.1 200") and b"hello over TLS" in response
                for client, alert in (
                    (None, "TLSV13_ALERT_CERTIFICATE_REQUIRED"),
                    ("nonmember", "TLSV1_ALERT_UNKNOWN_CA"),
                ):
                    observed = bytearray()
                    try:
                        get_http1(client, received=observed)
                    except ssl.SSLError as exc:
                        assert exc.reason == alert, exc
                        print(f"mTLS declined {client or 'anonymous'}: {exc.reason}")
                    else:
                        print(f"mTLS closed the {client or 'anonymous'} connection")
                    assert not observed, "unapproved client received application bytes"
                _, response = get_http1("member")
                assert response.startswith(b"HTTP/1.1 200") and b"hello over TLS" in response
                print(f"verified {protocol} mTLS HTTP/1.1 200 and recovery with the trusted client")
                if full_h2:
                    if tls12:
                        get_pinned_http2("member")
                    else:
                        get_http2("member")
                report_mapped_provider()
                return None
            if tls12:
                protocol, response = get_http1(version=ssl.TLSVersion.TLSv1_2)
                head, sep, body = response.partition(b"\r\n\r\n")
                assert protocol == "TLSv1.2", protocol
                assert head.splitlines()[0].startswith(b"HTTP/1.1 200 "), head
                assert sep and body == b"hello over TLS", body
                print("verified TLS 1.2 HTTP/1.1 200, expected body, clean TLS close")
                if full_h2:
                    get_pinned_http2()
                report_mapped_provider()
                return None
            for ca, host, code in [
                ("trusted.pem", "other.test", 62),
                ("other.pem", "fixture.test", 20),
            ]:
                try:
                    with tls(ca, host):
                        raise AssertionError("certificate verification should fail")
                except ssl.SSLCertVerificationError as exc:
                    assert exc.verify_code == code, (exc.verify_code, exc.verify_message)
                    print(f"normal certificate mismatch: verify_code={code}")
            with tls("trusted.pem") as conn:
                assert conn.selected_alpn_protocol() == "http/1.1"
                protocol = conn.version()
                peer_der = conn.getpeercert(binary_form=True)
                assert peer_der
                conn.sendall(b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: close\r\n\r\n")
                response = bytearray()
                while chunk := conn.recv(4096):
                    response.extend(chunk)
                assert response.startswith(b"HTTP/1.1 200")
                assert b"hello over TLS" in response
                print(f"verified HTTPS recovered: {protocol}, 200, clean TLS close")
            with tls("trusted.pem", alpn="h2") as conn:
                assert conn.selected_alpn_protocol() == "h2"
                conn.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + b"\0\0\0\x04\0\0\0\0\0")
                header = bytearray()
                while len(header) < 9:
                    part = conn.recv(9 - len(header))
                    assert part
                    header.extend(part)
                assert header[3] == 4 and header[5:9] == b"\0\0\0\0"
                print("verified h2 ALPN and first server SETTINGS frame")
            if full_h2:
                get_http2()
            report_mapped_provider()
            return peer_der
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)


def verify_reload_http2(work: Path, port: int, name: str, cert_file: Path) -> None:
    """Verify the leaf's key and HTTP/2 response on one fresh curl connection."""
    key = work / "reload-peer.pub"
    key.write_bytes(subprocess.check_output(
        ["openssl", "x509", "-in", str(cert_file), "-pubkey", "-noout"]
    ))
    empty_ca_dir = work / "empty-cas"
    empty_ca_dir.mkdir(exist_ok=True)
    response = work / "reload-h2-response.txt"
    exchange = subprocess.run(
        [
            "curl", "--disable", "--noproxy", "*", "--silent", "--show-error",
            "--http2", "--max-time", "5", "--cacert", str(work / "trusted.pem"),
            "--capath", str(empty_ca_dir), "--pinnedpubkey", str(key),
            "--cert", str(work / "member.pem"), "--key", str(work / "member.key"),
            "--resolve", f"{name}:{port}:127.0.0.1", "--write-out", "%{http_version} %{http_code}",
            "--output", str(response), f"https://{name}:{port}/",
        ],
        check=True, capture_output=True, text=True,
    )
    assert exchange.stdout == "2 200", (name, exchange.stdout)
    assert response.read_bytes() == b"hello over TLS", name


def verify_live_reload(
    binary: Path, work: Path, *, mtls: bool = False, reload_h2: bool = False,
) -> None:
    """Replace certificates in place while one listener process keeps serving."""
    port = loopback_port()
    certdir = work / "server/tls/test_fixtures"
    cert_file = certdir / "cert.pem"
    key_file = certdir / "key.pem"
    alt_cert_file = certdir / "alt_cert.pem"
    alt_key_file = certdir / "alt_key.pem"
    issue_alt_certificate(work)
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(
        SHANHAI_HOST="127.0.0.1",
        SHANHAI_PORT=str(port),
        SHANHAI_TLS_RELOAD_MS="100",
        SHANHAI_SNI_NAME="alt.fixture.test",
        SHANHAI_SNI_CERT=str(alt_cert_file),
        SHANHAI_SNI_KEY=str(alt_key_file),
    )
    if mtls:
        env["SHANHAI_MTLS_CA"] = str(work / "other.pem")

    def current_leaf(path: Path = cert_file) -> bytes:
        return ssl.PEM_cert_to_DER_cert(path.read_text())

    with subprocess.Popen(
        [str(binary)], env=env, cwd=work, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ) as server:
        def connect_raw():
            for _ in range(100):
                if server.poll() is not None:
                    raise RuntimeError("listener exited during live reload")
                try:
                    return socket.create_connection(("127.0.0.1", port), timeout=2)
                except ConnectionRefusedError:
                    time.sleep(0.02)
            raise AssertionError("listener did not become ready")

        def wrap_conn(name: str):
            ctx = ssl.create_default_context(cafile=str(work / "trusted.pem"))
            ctx.hostname_checks_common_name = False
            ctx.set_alpn_protocols(["http/1.1"])
            if mtls:
                ctx.load_cert_chain(str(work / "member.pem"), str(work / "member.key"))
            raw = connect_raw()
            try:
                conn = ctx.wrap_socket(
                    raw, server_hostname=name, suppress_ragged_eofs=False
                )
                assert conn.selected_alpn_protocol() == "http/1.1"
                return conn
            except BaseException:
                raw.close()
                raise

        def read_response(conn) -> bytes:
            data = bytearray()
            while b"\r\n\r\n" not in data:
                chunk = conn.recv(4096)
                assert chunk, "connection closed before a complete response head"
                data.extend(chunk)
            head, _, rest = data.partition(b"\r\n\r\n")
            lines = head.split(b"\r\n")
            assert lines[0].startswith(b"HTTP/1.1 200 "), lines[0]
            length = None
            for line in lines[1:]:
                if line.lower().startswith(b"content-length:"):
                    length = int(line.split(b":", 1)[1].strip())
            assert length is not None, "response has no Content-Length"
            body = bytearray(rest)
            while len(body) < length:
                chunk = conn.recv(4096)
                assert chunk, "connection closed before a complete response body"
                body.extend(chunk)
            assert b"hello over TLS" in body[:length]
            return bytes(body[:length])

        def peer_der(name: str = "fixture.test") -> bytes:
            with wrap_conn(name) as conn:
                der = conn.getpeercert(binary_form=True)
                assert der
                conn.sendall(
                    f"GET / HTTP/1.1\r\nHost: {name}\r\nConnection: close\r\n\r\n".encode("ascii")
                )
                read_response(conn)
                return der

        def wait_for_leaf(
            expected: bytes, *, name: str = "fixture.test", previous: bytes | None = None,
        ) -> bytes:
            deadline = time.monotonic() + 8
            last = None
            while time.monotonic() < deadline:
                assert server.poll() is None, "listener exited during live reload"
                try:
                    leaf = peer_der(name)
                except (OSError, ssl.SSLError):
                    time.sleep(0.05)
                    continue
                last = leaf
                if leaf == expected and (previous is None or leaf != previous):
                    return leaf
                time.sleep(0.05)
            fingerprint = hashlib.sha256(last).hexdigest() if last else "none"
            raise AssertionError(f"{name} did not serve expected leaf; last SHA-256={fingerprint}")

        try:
            first = current_leaf()
            alt_initial = current_leaf(alt_cert_file)
            wait_for_leaf(first)
            wait_for_leaf(alt_initial, name="alt.fixture.test")
            if reload_h2:
                verify_reload_http2(work, port, "fixture.test", cert_file)
                verify_reload_http2(work, port, "alt.fixture.test", alt_cert_file)
            issue_alt_certificate(work)
            alt_first = current_leaf(alt_cert_file)
            assert alt_first != alt_initial, "SNI-only replacement leaf did not change"
            wait_for_leaf(alt_first, name="alt.fixture.test", previous=alt_initial)
            assert peer_der() == first, "SNI-only replacement changed the default leaf"
            print("verified live SNI-only rotation without touching the default certificate")
            # Keep one established connection across the reload: it retains
            # the old session/certificate while new connections see the new leaf.
            persistent = wrap_conn("fixture.test")
            persistent.settimeout(5)
            persistent_leaf = persistent.getpeercert(binary_form=True)
            assert persistent_leaf == first
            persistent.sendall(
                b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: keep-alive\r\n\r\n"
            )
            read_response(persistent)
            issue_server_certificate(work)
            second = current_leaf()
            assert second != first, "replacement leaf did not change"
            wait_for_leaf(second, previous=first)
            wait_for_leaf(alt_first, name="alt.fixture.test")
            persistent.sendall(
                b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: close\r\n\r\n"
            )
            read_response(persistent)
            assert persistent.getpeercert(binary_form=True) == first
            persistent.close()
            print("verified live certificate reload without restarting the listener")
            print("verified established connection retained old state and SNI leaf")
            saved_cert = cert_file.read_bytes()
            cert_file.write_bytes(b"not a certificate\n")
            time.sleep(0.6)
            assert server.poll() is None, "listener exited on invalid certificate"
            assert peer_der() == second, "invalid replacement displaced the serving leaf"
            assert peer_der("alt.fixture.test") == alt_first, "SNI leaf changed on failed reload"
            print("verified failed live reload keeps the previous certificate")
            cert_file.write_bytes(saved_cert)
            # Concurrent connections during a replacement must all succeed and
            # see only the old or new valid leaf, never a failed handshake.
            observed = set()
            errors = []
            lock = threading.Lock()

            def probe_loop():
                for _ in range(6):
                    try:
                        leaf = peer_der()
                        with lock:
                            observed.add(leaf)
                    except BaseException as exc:  # noqa: BLE001
                        with lock:
                            errors.append(exc)

            issue_alt_certificate(work)
            alt_second = current_leaf(alt_cert_file)
            assert alt_second != alt_first, "SNI replacement leaf did not change"
            threads = [threading.Thread(target=probe_loop) for _ in range(4)]
            for thread in threads:
                thread.start()
            issue_server_certificate(work)
            third = current_leaf()
            assert third != second, "recovery leaf did not change"
            for thread in threads:
                thread.join()
            assert not errors, errors
            assert observed <= {second, third}, observed
            wait_for_leaf(third, previous=second)
            wait_for_leaf(alt_second, name="alt.fixture.test", previous=alt_first)
            assert server.poll() is None, "listener exited after live reload recovery"
            print("verified concurrent connections and SNI recovery across live reload")
            if mtls:
                print("verified trusted mTLS client across default and SNI live rotation")
            if reload_h2:
                verify_reload_http2(work, port, "fixture.test", cert_file)
                verify_reload_http2(work, port, "alt.fixture.test", alt_cert_file)
                assert server.poll() is None, "listener exited after the HTTP/2 checks"
                print("verified mTLS HTTP/2 200 with pinned default and SNI keys before and after reload")
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)


def check_served_certificate(work: Path, peer_der: bytes | None) -> str:
    pem = (work / "server/tls/test_fixtures/cert.pem").read_text()
    assert peer_der == ssl.PEM_cert_to_DER_cert(pem), "listener served a different leaf"
    return hashlib.sha256(peer_der).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--binary", type=Path,
        default=Path("_build/native/debug/build/examples/https/https.exe"),
    )
    parser.add_argument(
        "--full-h2", action="store_true",
        help="also check a full verified HTTP/2 exchange with installed curl",
    )
    parser.add_argument("--mtls", action="store_true", help="also check client certificate requirements")
    parser.add_argument("--restart-cert", action="store_true", help="verify a replacement leaf after restarting on the same owned loopback address")
    parser.add_argument("--tls12", action="store_true", help="verify TLS 1.2 HTTP/1.1; with --full-h2 also pin TLS 1.2 and 1.3 for HTTP/2")
    parser.add_argument("--reuse-h2", action="store_true",
                        help="require connection reuse across two mTLS HTTP/2 routes")
    parser.add_argument("--provider-only", action="store_true",
                        help="cross-check the running adapter release and pin two ordinary HTTPS GETs")
    parser.add_argument("--live-reload", action="store_true",
                        help="replace certificates without restarting the listening process")
    parser.add_argument("--reload-h2", action="store_true",
                        help="verify HTTP/2 with the initial and replacement keys on the mTLS reload listener")
    args = parser.parse_args()
    if args.reload_h2 and not (args.mtls and args.live_reload):
        parser.error("--reload-h2 requires --mtls and --live-reload")
    if args.provider_only and (args.full_h2 or args.mtls or args.restart_cert or args.tls12 or args.reuse_h2 or args.live_reload):
        parser.error("--provider-only is a standalone HTTPS provider check")
    if args.reuse_h2 and not (args.mtls and args.full_h2):
        parser.error("--reuse-h2 requires --mtls and --full-h2")
    binary = args.binary.resolve(strict=True)
    if platform.system() != "Linux":
        parser.error("the mapped-library check requires Linux procfs")
    if not __debug__:
        parser.error("run this verification without Python optimization")
    print(f"client: {platform.python_implementation()} {platform.python_version()}, {ssl.OPENSSL_VERSION}")
    with tempfile.TemporaryDirectory(prefix="shanhai-tls-verified-") as directory:
        work = Path(directory)
        make_fixtures(work)
        if args.provider_only:
            verify(binary, work, full_h2=False, provider_only=True)
            return
        restart_port = loopback_port() if args.restart_cert else None
        first_peer = verify(
            binary, work, full_h2=args.full_h2 and not args.tls12, port=restart_port
        )
        if args.restart_cert:
            first = check_served_certificate(work, first_peer)
            issue_server_certificate(work)
            second_peer = verify(binary, work, full_h2=False, port=restart_port)
            second = check_served_certificate(work, second_peer)
            assert first != second, "replacement leaf did not change"
            print(f"verified different configured leaf after rebind on 127.0.0.1:{restart_port}: {first} -> {second}")
        if args.tls12:
            verify(binary, work, full_h2=args.full_h2, tls12=True)
        if args.mtls:
            make_client_fixtures(work)
            verify(binary, work, full_h2=args.full_h2, mtls=True, tls12=args.tls12, reuse_h2=args.reuse_h2)
        if args.live_reload:
            verify_live_reload(binary, work, mtls=args.mtls, reload_h2=args.reload_h2)


if __name__ == "__main__":
    main()
