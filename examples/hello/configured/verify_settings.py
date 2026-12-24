"""Check a real native hello listener, file/environment precedence and safe failure."""
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from dev_process import Control, await_listener, owns_socket


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def served(executable, profile, port, env):
    with subprocess.Popen([executable, "--config", profile], env=env,
                          stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) as worker:
        try:
            await_listener(worker, port, Control(), label="hello profile")
            client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                client.connect()
                peer = client.sock.getsockname()[1]
                deadline = time.monotonic() + 2
                while not owns_socket(worker.pid, port, "01", peer=peer):
                    if time.monotonic() > deadline or worker.poll() is not None:
                        raise RuntimeError("refusing to send to a socket not owned by hello")
                    time.sleep(0.025)
                client.request("GET", "/", headers={"Connection": "close"})
                with client.getresponse() as response:
                    if (response.status, response.read(64)) != (200, "hello, 山海".encode()):
                        raise RuntimeError("wrong hello response")
            finally:
                client.close()
        finally:
            if worker.poll() is None:
                worker.terminate()
            try:
                worker.wait(timeout=3)
            except subprocess.TimeoutExpired:
                worker.kill()
                worker.wait()


def rejected(executable, profile, env, expected):
    result = subprocess.run([executable, "--config", profile], env=env, capture_output=True,
                            timeout=4)
    text = result.stderr + result.stdout
    if (result.returncode != 1 or expected not in text or b"private-marker" in text):
        raise AssertionError("wrong rejection or diagnostic echoed untrusted data")


def verify(executable):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env["SHANHAI_HOST"] = "127.0.0.1"
    with tempfile.TemporaryDirectory() as scratch:
        profile = Path(scratch) / "private-marker.json"
        port = free_port()
        profile.write_text(json.dumps({"port": port, "max_connections": 7}), encoding="utf-8")
        served(executable, profile, port, env)
        with socket.socket() as unavailable:
            unavailable.bind(("127.0.0.1", 0))
            port = free_port()
            profile.write_text(json.dumps({"port": unavailable.getsockname()[1]}).ljust(8192),
                               encoding="utf-8")
            served(executable, profile, port, {**env, "SHANHAI_PORT": str(port)})
        profile.write_text('{"port":"private-marker"}', encoding="utf-8")
        rejected(executable, profile, {**env, "SHANHAI_PORT": str(port)}, b"profile port")
        profile.write_text('{"private-marker":1}', encoding="utf-8")
        rejected(executable, profile, env, b"unknown listener profile field")
        profile.write_bytes(b"{}" + b" " * 8191)
        rejected(executable, profile, env, b"exceeds 8192 bytes")
        profile.write_bytes(b"\xff")
        rejected(executable, profile, env, b"not UTF-8")
        profile.write_bytes(b"{}")
        rejected(executable, profile, {**env, "SHANHAI_PORT": "private-marker"},
                 b"environment override")
        rejected(executable, profile, {**env, "SHANHAI_HOST": "private-marker"},
                 b"listener startup failed")
        profile.unlink()
        rejected(executable, profile, env, b"cannot read listener profile")
    print("Verified the native hello profile, environment precedence and redacted failures.")


if __name__ == "__main__":
    verify(str(Path(sys.argv[1]).resolve(strict=True)))
