"""Check the embedded-asset release artifact from a binary-only directory."""
import http.client
from pathlib import Path
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time


def verify(binary):
    asset_dir = Path(__file__).resolve().parent / "assets"
    cases = [
        ("index.html", "text/html; charset=utf-8"),
        ("app.css", "text/css; charset=utf-8"),
        ("pixel.bin", "application/octet-stream"),
    ]
    expected = [(name, media, (asset_dir / name).read_bytes()) for name, media in cases]
    with tempfile.TemporaryDirectory(prefix="shanhai-resource-deploy-") as directory:
        executable = shutil.copy2(binary, Path(directory) / "resource_demo")
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        env = {name: value for name, value in os.environ.items() if not name.startswith("SHANHAI_")}
        env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
        with subprocess.Popen([executable], cwd=directory, env=env) as worker:
            try:
                connection = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
                try:
                    deadline = time.monotonic() + 5
                    while True:
                        if worker.poll() is not None:
                            raise RuntimeError(f"resource server exited: {worker.returncode}")
                        try:
                            connection.connect()
                            break
                        except ConnectionRefusedError:
                            if time.monotonic() >= deadline:
                                raise
                            time.sleep(0.05)
                    for name, media, body in expected:
                        connection.request("GET", f"/assets/{name}")
                        response = connection.getresponse()
                        if (
                            response.status != 200
                            or response.getheader("Content-Type") != media
                            or response.getheader("Content-Length") != str(len(body))
                            or response.read() != body
                        ):
                            raise RuntimeError(f"unexpected embedded asset response: {name}")
                    if worker.poll() is not None:
                        raise RuntimeError(f"resource server exited: {worker.returncode}")
                finally:
                    connection.close()
            finally:
                if worker.poll() is None:
                    worker.terminate()
                    try:
                        worker.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        worker.kill()
                        worker.wait()
    print("resource deployment verified: HTML, CSS and binary bytes from executable-only directory")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify_deploy.py BUILT_EXECUTABLE")
    verify(Path(sys.argv[1]).resolve(strict=True))
