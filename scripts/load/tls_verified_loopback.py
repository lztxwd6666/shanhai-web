#!/usr/bin/env python3
"""Verify the native HTTPS example on owned IPv4 loopback (Linux).

From the repository root:
    moon build --target native examples/https
    python3 -B scripts/load/tls_verified_loopback.py
    python3 -B scripts/load/tls_verified_loopback.py --full-h2

Requires Python 3, the installed openssl executable (for ephemeral fixtures),
and Linux procfs for the server's mapped-library diagnostic. Exercises one
server/runtime combination, not a release range or mTLS. With --full-h2,
requires an installed curl with HTTP/2 support and verifies a full response.
"""

import argparse
import ctypes
import os
from pathlib import Path
import platform
import socket
import ssl
import subprocess
import tempfile
import time


def make_fixtures(work: Path) -> None:
    certdir = work / "server/tls/test_fixtures"
    certdir.mkdir(parents=True)

    def openssl(*args: str) -> None:
        subprocess.run(
            ["openssl", *args], cwd=work, check=True, capture_output=True
        )

    for root in ("trusted", "other"):
        openssl(
            "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-subj", f"/CN=Shanhai local {root} fixture CA",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-keyout", f"{root}.key", "-out", f"{root}.pem",
        )
    openssl(
        "req", "-new", "-newkey", "rsa:2048", "-nodes",
        "-subj", "/CN=fixture.test", "-keyout", str(certdir / "key.pem"),
        "-out", "server.csr",
    )
    (work / "server.ext").write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "extendedKeyUsage=serverAuth\nsubjectAltName=DNS:fixture.test\n"
    )
    openssl(
        "x509", "-req", "-in", "server.csr", "-CA", "trusted.pem",
        "-CAkey", "trusted.key", "-CAcreateserial", "-days", "2",
        "-extfile", "server.ext", "-out", str(certdir / "cert.pem"),
    )


def verify(binary: Path, work: Path, *, full_h2: bool) -> None:
    with socket.socket() as reserving:
        reserving.bind(("127.0.0.1", 0))
        port = reserving.getsockname()[1]

    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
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

        def tls(ca, name="fixture.test", alpn="http/1.1"):
            ctx = ssl.create_default_context(cafile=str(work / ca))
            ctx.hostname_checks_common_name = False
            ctx.set_alpn_protocols([alpn])
            with_raw = connect()
            try:
                return ctx.wrap_socket(
                    with_raw, server_hostname=name, suppress_ragged_eofs=False
                )
            except BaseException:
                with_raw.close()
                raise

        try:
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
                output = work / "h2-response.txt"
                empty_ca_dir = work / "empty-cas"
                empty_ca_dir.mkdir()
                curl_version = subprocess.check_output(
                    ["curl", "--disable", "--version"], text=True
                ).splitlines()[0]
                exchange = subprocess.run(
                    [
                        "curl", "--disable", "--noproxy", "*", "--silent",
                        "--show-error", "--http2", "--max-time", "5",
                        "--cacert", str(work / "trusted.pem"),
                        "--capath", str(empty_ca_dir),
                        "--resolve", f"fixture.test:{port}:127.0.0.1",
                        "--output", str(output),
                        "--write-out", "%{http_version} %{http_code}",
                        f"https://fixture.test:{port}/",
                    ],
                    check=True, capture_output=True, text=True,
                )
                assert exchange.stdout == "2 200", exchange.stdout
                assert output.read_bytes() == b"hello over TLS"
                print(f"verified full h2 response: HTTP/2 200, expected body ({curl_version})")
            maps = Path(f"/proc/{server.pid}/maps").read_text().splitlines()
            paths = {x.split()[-1] for x in maps if "/libssl.so." in x}
            assert len(paths) == 1, paths
            loaded = ctypes.CDLL(paths.pop()).OpenSSL_version
            loaded.argtypes = [ctypes.c_int]
            loaded.restype = ctypes.c_char_p
            print("mapped server OpenSSL:", loaded(0).decode())
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)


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
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    if platform.system() != "Linux":
        parser.error("the mapped-library check requires Linux procfs")
    if not __debug__:
        parser.error("run this verification without Python optimization")
    print(f"client: {platform.python_implementation()} {platform.python_version()}, {ssl.OPENSSL_VERSION}")
    with tempfile.TemporaryDirectory(prefix="shanhai-tls-verified-") as directory:
        work = Path(directory)
        make_fixtures(work)
        verify(binary, work, full_h2=args.full_h2)


if __name__ == "__main__":
    main()
