#!/usr/bin/env python3
"""Adversarial smoke test for the Shanhai server's DoS defences.

This is deliberately small and dependency-free. It launches a real server
binary, attacks it with the shapes the roadmap promises to resist, and then
checks that a well-behaved client is still served promptly.

Attacks exercised:

  * slowloris — N connections trickle a request head one byte at a time
  * idle keep-alive — M connections connect and send nothing
  * a declared-but-never-sent body (`Content-Length` with no bytes)

Exit status is 0 only when every assertion holds, so it can gate CI.
"""

from __future__ import annotations

import argparse
import os
import socket
import subprocess
import sys
import time


def connect(host: str, port: int, timeout: float = 5.0) -> socket.socket:
    sock = socket.create_connection((host, port), timeout=timeout)
    sock.settimeout(timeout)
    return sock


def wait_for_port(host: str, port: int, deadline_s: float = 10.0) -> None:
    end = time.monotonic() + deadline_s
    while time.monotonic() < end:
        try:
            sock = connect(host, port, timeout=0.5)
            sock.close()
            return
        except OSError:
            time.sleep(0.05)
    raise SystemExit(f"server did not listen on {host}:{port} within {deadline_s}s")


def read_all(sock: socket.socket, limit: int = 65536) -> bytes:
    chunks = []
    total = 0
    while total < limit:
        try:
            data = sock.recv(4096)
        except (socket.timeout, ConnectionResetError, OSError):
            break
        if not data:
            break
        chunks.append(data)
        total += len(data)
    return b"".join(chunks)


def healthy_request(host: str, port: int) -> tuple[int, float]:
    """Return (status_line, elapsed). Fails loudly on anything but 200."""
    started = time.monotonic()
    sock = connect(host, port)
    try:
        sock.sendall(b"GET / HTTP/1.1\r\nHost: smoke\r\nConnection: close\r\n\r\n")
        data = read_all(sock)
    finally:
        sock.close()
    elapsed = time.monotonic() - started
    first_line = data.split(b"\r\n", 1)[0].decode("latin-1") if data else "<empty>"
    if not first_line.startswith("HTTP/1.1 200"):
        raise SystemExit(f"healthy request failed: {first_line!r}")
    return first_line, elapsed


def half_head(host: str, port: int) -> socket.socket:
    sock = connect(host, port)
    sock.sendall(b"GET / HTTP/1.1\r\nHost: slow\r\nAccept: */*\r\n")
    return sock


def slow_body(host: str, port: int) -> socket.socket:
    sock = connect(host, port)
    sock.sendall(
        b"POST / HTTP/1.1\r\nHost: slow\r\nContent-Length: 100\r\n\r\nx"
    )
    return sock


def trickle(sockets: list[socket.socket], seconds: float) -> None:
    """Send one byte per socket every 50 ms; stop early once all are closed."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        alive = 0
        for sock in sockets:
            try:
                sock.sendall(b"A")
                alive += 1
            except OSError:
                pass
        if alive == 0:
            return
        time.sleep(0.05)


def free_port(host: str) -> int:
    """Pick a free port. There is a small race between close and the server's
    bind, which is acceptable for a smoke test; the alternative is parsing the
    server's log for the bound port."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return sock.getsockname()[1]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True, help="path to the server executable")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0, help="0 picks a free port")
    parser.add_argument("--attackers", type=int, default=50)
    parser.add_argument("--idle", type=int, default=50)
    parser.add_argument("--deadline-ms", type=int, default=1500)
    args = parser.parse_args()
    if args.port == 0:
        args.port = free_port(args.host)

    env = dict(os.environ)
    env.update(
        {
            "SHANHAI_HOST": args.host,
            "SHANHAI_PORT": str(args.port),
            "SHANHAI_HEAD_TIMEOUT_MS": str(args.deadline_ms),
            "SHANHAI_BODY_TIMEOUT_MS": str(args.deadline_ms),
            "SHANHAI_IDLE_TIMEOUT_MS": "1000",
        }
    )

    server = subprocess.Popen([args.binary], env=env, stdout=subprocess.DEVNULL)
    failures: list[str] = []
    try:
        wait_for_port(args.host, args.port)

        # Baseline before any attack.
        healthy_request(args.host, args.port)

        slow_heads = [half_head(args.host, args.port) for _ in range(args.attackers)]
        slow_bodies = [slow_body(args.host, args.port) for _ in range(max(1, args.attackers // 5))]
        idle = [connect(args.host, args.port) for _ in range(args.idle)]

        # With every attacker mid-request, a normal client must still be served.
        _, elapsed = healthy_request(args.host, args.port)
        print(f"healthy request under attack: {elapsed * 1000:.1f} ms")
        if elapsed > 2.0:
            failures.append(f"healthy request took {elapsed:.2f}s under attack")

        # Keep trickling through the deadline window.
        trickle(slow_heads, (args.deadline_ms / 1000.0) + 1.0)

        # Every half-request must have been answered with 408 and closed.
        for i, sock in enumerate(slow_heads):
            data = read_all(sock)
            sock.close()
            if b"408" not in data:
                failures.append(f"slow head {i} got {data[:40]!r}, want 408")
                break
        for i, sock in enumerate(slow_bodies):
            data = read_all(sock)
            sock.close()
            if b"408" not in data:
                failures.append(f"slow body {i} got {data[:40]!r}, want 408")
                break
        for i, sock in enumerate(idle):
            data = read_all(sock)
            sock.close()
            if data:
                failures.append(f"idle connection {i} got {data[:40]!r}, want silent close")
                break

        # And after the attack the server is still healthy.
        healthy_request(args.host, args.port)
    finally:
        server.terminate()
        try:
            server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()

    if failures:
        for line in failures:
            print(f"FAIL: {line}", file=sys.stderr)
        return 1
    print("dos smoke: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
