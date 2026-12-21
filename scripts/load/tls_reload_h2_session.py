"""Verify a live mTLS HTTP/2 session during certificate reload or graceful shutdown."""

import argparse
import os
from pathlib import Path
import signal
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


def verify(binary, work, *, mode="default"):
    make_fixtures(work)
    make_client_fixtures(work)
    port = loopback_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port),
               SHANHAI_TLS_RELOAD_MS="100", SHANHAI_MTLS_CA=str(work / "other.pem"))
    rotate = issue_server_certificate
    if mode in ("sni", "sni-tls12"):
        certdir = work / "server/tls/test_fixtures"
        issue_alt_certificate(work)
        env.update(SHANHAI_SNI_NAME="alt.fixture.test",
                   SHANHAI_SNI_CERT=str(certdir / "alt_cert.pem"),
                   SHANHAI_SNI_KEY=str(certdir / "alt_key.pem"))
        rotate = issue_alt_certificate
    if mode == "shutdown":
        env.pop("SHANHAI_TLS_RELOAD_MS")
        env["SHANHAI_SHUTDOWN_TIMEOUT_MS"] = "1500"
    log = work / "listener.log"
    client_script = Path(__file__).with_suffix(".cjs").resolve()
    with log.open("wb") as diagnostics:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), server)
            client = subprocess.Popen(["node", client_script, str(port), mode], cwd=work,
                                      stdin=subprocess.PIPE)
            try:
                wait_until(lambda: (work / "first-h2-ready").exists(), server, client)
                if mode == "shutdown":
                    server.terminate()
                    client_status = client.wait(timeout=8)
                    server_status = server.wait(timeout=5)
                    # Peer-observed GOAWAY, not the process status alone, proves
                    # the server drained the idle session before terminating.
                    if client_status or server_status not in (0, -signal.SIGTERM):
                        raise RuntimeError(
                            f"HTTPS/2 shutdown status: client {client_status}, server {server_status}\n"
                            + log.read_text(encoding="utf-8", errors="replace")
                        )
                    if not (work / "h2-goaway-verified").exists():
                        raise RuntimeError("independent peer did not verify graceful GOAWAY")
                    return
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
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--sni-only", dest="mode", action="store_const", const="sni",
                       help="rotate only the alternate SNI leaf")
    modes.add_argument("--sni-tls12", dest="mode", action="store_const", const="sni-tls12",
                       help="verify alternate SNI leaf rotation on TLS 1.2 sessions")
    modes.add_argument("--shutdown", dest="mode", action="store_const", const="shutdown",
                       help="observe graceful GOAWAY on an idle verified TLS 1.3 session")
    parser.set_defaults(mode="default")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-mtls-h2-reload-") as directory:
        verify(binary, Path(directory), mode=args.mode)


if __name__ == "__main__":
    main()
