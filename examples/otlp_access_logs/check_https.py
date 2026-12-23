"""Check exact child traceparent over an independent owned H2-only HTTPS peer."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "scripts" / "load"))
from client_default_loopback import make_fixtures


def main(binary):
    with tempfile.TemporaryDirectory(prefix="shanhai-otlp-trace-https-") as directory:
        work = Path(directory)
        make_fixtures(work)
        ready, wire = work / "port", work / "wire.json"
        with subprocess.Popen([
            "node", str(HERE / "trace_https_peer.cjs"), str(work / "server.pem"),
            str(work / "server.key"), str(ready), str(wire),
        ]) as peer:
            try:
                deadline = time.monotonic() + 5
                while not (ready.exists() and ready.stat().st_size):
                    if peer.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("HTTPS trace fixture did not become ready")
                    time.sleep(0.05)
                subprocess.run(
                    [sys.executable, "-B", str(HERE / "check.py"), binary, str(wire)],
                    env={
                        **os.environ,
                        "SHANHAI_OTLP_HTTPS_PEER_PORT": ready.read_text(),
                        "SHANHAI_OTLP_HTTPS_PEER_CA": str(work / "ca.pem"),
                    },
                    check=True,
                    timeout=15,
                )
            finally:
                peer.terminate()
                try:
                    peer.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    peer.kill()
                    peer.wait(timeout=3)
                    raise RuntimeError("HTTPS trace fixture did not stop")
    print("HTTP/2-only verified HTTPS peer received the exact exported child on both same-origin hops")


if __name__ == "__main__":
    main(sys.argv[1])
