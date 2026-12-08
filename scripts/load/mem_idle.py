#!/usr/bin/env python3
"""RSS cost of idle connections: HTTP/1.1 keep-alive vs. a silent socket.

Launches the hello server, then for each connection count (default 0, 100,
1000) opens *keep-alive* connections that have each completed one request and
are now waiting for the next, and samples the server's resident set size from
`/proc/<pid>/smaps_rollup` (falling back to `/proc/<pid>/status` VmRSS).

Two notes on what is measured:

  * A connection that has never sent a byte is not the interesting case: the
    server's protocol sniff (`sniff_h2`) allocates only 14 bytes while it waits,
    so a silent socket is nearly free. The steady state users pay for is the
    connection that finished a request; the HTTP/1.x driver has allocated its
    16 KiB `Connection` buffer by then. This script also reports the silent
    case so the two are distinguishable rather than conflated.
  * RSS is the whole process, including the runtime, the thread stacks and the
    allocator's retained pages. Bytes/connection below is `(RSS_with_N -
    RSS_at_0) / N`, so it is the marginal cost over the baseline, not an
    absolute per-connection footprint.

Usage:

    python3 scripts/load/mem_idle.py
    python3 scripts/load/mem_idle.py --counts 0,100,1000 --binary path/to/hello.exe

Exit status is 0 only when every connection was accepted and answered. The
server is always terminated; no ports or processes are left behind.
"""

from __future__ import annotations

import argparse
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

KIB = 1024
REQUEST = b"GET / HTTP/1.1\r\nHost: bench\r\nConnection: keep-alive\r\n\r\n"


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


def rss_kib(pid: int) -> int:
    """Resident set size in KiB from smaps_rollup, else status VmRSS."""
    try:
        with open(f"/proc/{pid}/smaps_rollup") as handle:
            for line in handle:
                if line.startswith("Rss:"):
                    return int(line.split()[1])
    except OSError:
        pass
    with open(f"/proc/{pid}/status") as handle:
        for line in handle:
            if line.startswith("VmRSS:"):
                return int(line.split()[1])
    raise SystemExit(f"could not read RSS of pid {pid}")


def open_keepalive(host: str, port: int, count: int) -> list[socket.socket]:
    """Open `count` connections, each carrying one completed request."""
    socks: list[socket.socket] = []
    for _ in range(count):
        sock = socket.create_connection((host, port), timeout=10.0)
        sock.settimeout(10.0)
        sock.sendall(REQUEST)
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                sock.close()
                raise SystemExit("connection closed while reading a response")
            buf += chunk
        if not buf.startswith(b"HTTP/1.1 200"):
            sock.close()
            raise SystemExit(f"unexpected response: {buf[:40]!r}")
        socks.append(sock)
    return socks


def open_silent(host: str, port: int, count: int) -> list[socket.socket]:
    """Open `count` connections that never send a byte."""
    socks = []
    for _ in range(count):
        socks.append(socket.create_connection((host, port), timeout=10.0))
    return socks


def close_all(socks: list[socket.socket]) -> None:
    for sock in socks:
        try:
            sock.close()
        except OSError:
            pass


def terminate(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=5.0)
    except subprocess.TimeoutExpired:
        proc.kill()
        try:
            proc.wait(timeout=5.0)
        except subprocess.TimeoutExpired:
            print("warning: server ignored SIGKILL", file=sys.stderr)


def launch(binary: Path, host: str, port: int, max_connections: int,
           stderr_path: str) -> subprocess.Popen[bytes]:
    env = dict(os.environ)
    env.update(
        {
            "SHANHAI_HOST": host,
            "SHANHAI_PORT": str(port),
            # Connections must survive the sweep; the default 15 s idle timeout
            # would close them if the machine is loaded.
            "SHANHAI_IDLE_TIMEOUT_MS": "300000",
            "SHANHAI_MAX_CONNECTIONS": str(max_connections),
        }
    )
    handle = open(stderr_path, "wb")
    try:
        proc = subprocess.Popen(
            [str(binary)], env=env, stdout=subprocess.DEVNULL, stderr=handle
        )
    finally:
        handle.close()
    return proc


def level(binary: Path, host: str, count: int, max_connections: int,
          stderr_path: str) -> tuple[int, int]:
    """RSS of a fresh server after `count` idle keep-alive connections.

    Each level gets its own process: closing connections does not return their
    pages to the OS immediately (the runtime and allocator retain them), so
    reusing one process would let the previous level's footprint inflate the
    next level's delta. A fresh process makes `RSS(N) - RSS(0)` the true
    marginal cost of N connections.
    """
    port = free_port(host)
    proc = launch(binary, host, port, max_connections, stderr_path)
    socks: list[socket.socket] = []
    try:
        wait_for_port(host, port, proc)
        time.sleep(0.2)
        idle_kib = rss_kib(proc.pid)
        socks = open_keepalive(host, port, count)
        time.sleep(0.3)
        loaded_kib = rss_kib(proc.pid)
        return idle_kib, loaded_kib
    finally:
        close_all(socks)
        terminate(proc)


def silent_level(binary: Path, host: str, count: int, max_connections: int,
                 stderr_path: str) -> tuple[int, int]:
    """RSS after `count` sockets that connected but never sent a byte."""
    port = free_port(host)
    proc = launch(binary, host, port, max_connections, stderr_path)
    socks: list[socket.socket] = []
    try:
        wait_for_port(host, port, proc)
        time.sleep(0.2)
        idle_kib = rss_kib(proc.pid)
        socks = open_silent(host, port, count)
        time.sleep(0.3)
        return idle_kib, rss_kib(proc.pid)
    finally:
        close_all(socks)
        terminate(proc)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default=str(default_binary()),
                        help="path to the hello server executable")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--counts", default="0,100,1000",
                        help="comma-separated connection counts")
    args = parser.parse_args()

    binary = Path(args.binary)
    if not binary.is_file():
        raise SystemExit(
            f"server binary not found: {binary}\n"
            "build it with: moon build examples/hello --target native --release "
            "--target-dir _build/bench_hello"
        )
    counts = [int(part) for part in args.counts.split(",") if part]
    max_connections = max(5000, max(counts) + 16)
    stderr_path = "/tmp/shanhai_mem_idle_stderr.log"

    def on_signal(signum: int, _frame: object) -> None:
        raise SystemExit(f"interrupted by signal {signum}")

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    try:
        _, base_kib = level(binary, args.host, 0, max_connections, stderr_path)
        print("idle keep-alive connections (each completed one request):")
        print(f"  baseline RSS (fresh process, no connections): {base_kib} KiB")
        print(f"  {'conns':>6} {'RSS KiB':>9} {'delta KiB':>10} {'bytes/conn':>11}")
        print(f"  {'0':>6} {base_kib:>9} {'0':>10} {'-':>11}")
        for count in counts:
            if count == 0:
                continue
            _, loaded_kib = level(
                binary, args.host, count, max_connections, stderr_path
            )
            delta = loaded_kib - base_kib
            print(
                f"  {count:>6} {loaded_kib:>9} {delta:>10} "
                f"{delta * KIB / count:>11,.0f}"
            )
        silent = max(counts)
        if silent > 0:
            _, silent_kib = silent_level(
                binary, args.host, silent, max_connections, stderr_path
            )
            delta = silent_kib - base_kib
            print("silent sockets that never sent a byte (never entered a driver):")
            print(
                f"  {silent:>6} {silent_kib:>9} {delta:>10} "
                f"{delta * KIB / silent:>11,.0f}"
            )
    except SystemExit as exc:
        if exc.code not in (0, None):
            print(f"FAIL: {exc.code}", file=sys.stderr)
        raise
    finally:
        try:
            os.unlink(stderr_path)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
