#!/usr/bin/env python3
"""Learn HTTP/3 via Alt-Svc on an owned, verified HTTPS origin."""
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

from h3_restart_certificate import prepare
from h3_smoke import HOST, SERVER_NAME


def shared_port():
    for _ in range(8):
        with socket.socket() as tcp, socket.socket(type=socket.SOCK_DGRAM) as udp:
            tcp.bind((HOST, 0))
            port = tcp.getsockname()[1]
            try:
                udp.bind((HOST, port))
            except OSError:
                continue
            return port
    raise RuntimeError("no owned TCP/UDP loopback port was available")


def verify(binary, work, library):
    prepare(work)
    port = shared_port()
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_DISCOVERY_DEMO="1")
    cache, headers, body = (work / name for name in ("alt-svc", "headers", "response"))
    command = [
        "curl", "-q", "--silent", "--show-error", "--http2",
        "--noproxy", "*", "--resolve", f"{SERVER_NAME}:{port}:{HOST}",
        "--cacert", str(work / "ca.pem"), "--max-time", "4",
        "--alt-svc", str(cache), "--dump-header", str(headers),
        "--output", str(body), "--write-out", "%{http_version} %{response_code}",
        f"https://{SERVER_NAME}:{port}/",
    ]
    with subprocess.Popen([binary], cwd=work, env=env, stdout=subprocess.DEVNULL) as server:
        try:
            deadline = time.monotonic() + 4
            while True:
                if server.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("the example did not start on owned loopback")
                try:
                    with socket.create_connection((HOST, port), timeout=0.2):
                        break
                except ConnectionRefusedError:
                    time.sleep(0.025)
            first = subprocess.run(command, check=True, capture_output=True, timeout=5)
            assert first.stdout == b"2 200" and body.read_bytes() == b"hello from the same origin"
            expected = f'h3=":{port}"; ma=60'.encode()
            assert [line.split(b":", 1)[1].strip() for line in headers.read_bytes().splitlines()
                    if line.lower().startswith(b"alt-svc:")] == [expected]
            # No explicit HTTP/3 flag: the learned cache selects the transport.
            second = subprocess.run(
                [arg for arg in command if arg != "--http2"],
                capture_output=True, timeout=5, check=True,
            )
            assert second.stdout == b"3 200" and body.read_bytes() == b"hello from the same origin", second.stdout
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)
    print("verified same-origin Alt-Svc discovery: HTTPS/2 → HTTP/3 with exact body")


if __name__ == "__main__":
    binary = Path("_build/h3_example/native/release/build/examples/h3/h3.exe").resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-alt-svc-") as tmp:
        verify(binary, Path(tmp) / "fixture", library)
