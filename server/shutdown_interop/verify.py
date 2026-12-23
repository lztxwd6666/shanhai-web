"""Exercise a normal SIGTERM of a disposable native HTTP service."""
import http.client
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import closing


def until(action):
    deadline = time.monotonic() + 5
    while not action():
        if time.monotonic() >= deadline:
            raise RuntimeError("shutdown fixture synchronization timed out")
        time.sleep(0.02)


def verify(executable):
    with socket.socket() as reserved:
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port), SHANHAI_SHUTDOWN_TIMEOUT_MS="7000")
    with tempfile.TemporaryDirectory(prefix="shanhai-drain-") as scratch:
        control = Path(scratch)
        with subprocess.Popen([executable, scratch], env=env) as worker:
            try:
                with (
                    closing(http.client.HTTPConnection("127.0.0.1", port, timeout=4)) as idle,
                    closing(http.client.HTTPConnection("127.0.0.1", port, timeout=4)) as active,
                ):
                    def listener_ready():
                        if worker.poll() is not None:
                            raise RuntimeError(f"service exited: {worker.returncode}")
                        try:
                            idle.connect()
                        except ConnectionRefusedError:
                            return False
                        return True

                    until(listener_ready)
                    idle.request("GET", "/ready")
                    with idle.getresponse() as response:
                        assert (response.status, response.read()) == (200, b"ready")
                    assert idle.sock is not None
                    active.request("GET", "/report")
                    until(lambda: (control / "entered").is_file())
                    worker.send_signal(signal.SIGTERM)
                    # Do not release the accepted request until shutdown is
                    # observable on the separate idle keep-alive connection.
                    assert idle.sock.recv(1) == b""
                    assert worker.poll() is None
                    (control / "release").touch()
                    with active.getresponse() as response:
                        assert (response.status, response.read()) == (200, b"report complete")
                exit_code = worker.wait(timeout=4)
                assert exit_code in (0, -signal.SIGTERM), exit_code
            finally:
                if worker.poll() is None:
                    worker.kill()
                    worker.wait(timeout=4)
    print(f"verified SIGTERM: idle connection closed, accepted report completed, process status {exit_code}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify.py BUILT_EXECUTABLE")
    verify(Path(sys.argv[1]).resolve(strict=True))
