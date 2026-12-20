"""Verify an established mTLS HTTP/2 session across a successful reload."""

import argparse
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

from tls_verified_loopback import (
    issue_alt_certificate, issue_server_certificate, loopback_port, make_client_fixtures, make_fixtures,
)


def wait_until(probe, *processes):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        for process in processes:
            if process.poll() is not None:
                raise RuntimeError(f"fixture process exited with status {process.returncode}")
        if probe():
            return
        time.sleep(0.025)
    raise RuntimeError("fixture did not reach its expected state")


def accepts_loopback(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            return True
    except ConnectionRefusedError:
        return False


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=3)


def verify(binary, work, *, sni_only=False):
    make_fixtures(work)
    make_client_fixtures(work)
    port = loopback_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port),
               SHANHAI_TLS_RELOAD_MS="100", SHANHAI_MTLS_CA=str(work / "other.pem"))
    rotate = issue_server_certificate
    if sni_only:
        certdir = work / "server/tls/test_fixtures"
        issue_alt_certificate(work)
        env.update(SHANHAI_SNI_NAME="alt.fixture.test",
                   SHANHAI_SNI_CERT=str(certdir / "alt_cert.pem"),
                   SHANHAI_SNI_KEY=str(certdir / "alt_key.pem"))
        rotate = issue_alt_certificate
    log = work / "listener.log"
    client_script = Path(__file__).with_suffix(".cjs").resolve()
    with log.open("wb") as diagnostics:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), server)
            client = subprocess.Popen(["node", client_script, str(port),
                                       "sni" if sni_only else "default"], cwd=work,
                                      stdin=subprocess.PIPE)
            try:
                wait_until(lambda: (work / "first-h2-ready").exists(), server, client)
                log_offset = log.stat().st_size
                rotate(work)
                wait_until(lambda: b"TLS certificate reloaded\n" in log.read_bytes()[log_offset:],
                           server, client)
                client.communicate(b"reload\n", timeout=8)
                if client.returncode or server.poll() is not None:
                    raise RuntimeError("established mTLS HTTP/2 reload verification failed")
            finally:
                stop(client)
        finally:
            stop(server)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path,
                        default=Path("_build/native/debug/build/examples/https/https.exe"))
    parser.add_argument("--sni-only", action="store_true",
                        help="rotate only the alternate SNI leaf")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-mtls-h2-reload-") as directory:
        verify(binary, Path(directory), sni_only=args.sni_only)


if __name__ == "__main__":
    main()
