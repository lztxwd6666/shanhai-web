"""Shared helpers for the load and memory scripts.

`bench_e2e.py` and `mem_idle.py` both launch the same example server and wait
for it to listen; the port/readiness probe and the binary path live here so a
change to either reaches both runs.

`smoke.py` and `http2_smoke.py` predate this module and keep their own copies:
they are CI jobs and are left untouched here.
"""

from __future__ import annotations

import socket
import subprocess
import time
from pathlib import Path


def repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def default_binary() -> Path:
    return (
        repo_root()
        / "_build"
        / "bench_hello"
        / "native"
        / "release"
        / "build"
        / "examples"
        / "hello"
        / "hello.exe"
    )


def free_port(host: str) -> int:
    """Pick a free port.

    There is a small race between close and the server's bind; if the server
    loses it, `wait_for_port` fails and the run aborts with a clear message
    instead of measuring a different process.
    """
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return sock.getsockname()[1]


def wait_for_port(host: str, port: int, proc: subprocess.Popen[bytes],
                  deadline_s: float = 15.0) -> None:
    end = time.monotonic() + deadline_s
    while time.monotonic() < end:
        if proc.poll() is not None:
            raise SystemExit(
                f"server exited before listening (status {proc.returncode})"
            )
        try:
            socket.create_connection((host, port), timeout=0.5).close()
            return
        except OSError:
            time.sleep(0.02)
    raise SystemExit(f"server did not listen on {host}:{port} within {deadline_s}s")
