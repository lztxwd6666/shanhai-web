#!/usr/bin/env python3
"""Measure a paced, fixed-size HTTP/1.1 loopback exchange with examples/hello."""
import http.client
import json
import math
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

LOOPBACK = "127.0.0.1"
BODY = "hello, 山海".encode()
WARMUP = 5
SAMPLES = 40
SPACING = 0.05


def measure(port: int) -> dict:
    times = []
    connection = http.client.HTTPConnection(LOOPBACK, port, timeout=2)
    try:
        for index in range(WARMUP + SAMPLES):
            start = time.monotonic_ns()
            connection.request("GET", "/")
            response = connection.getresponse()
            body = response.read(len(BODY) + 1)
            if response.status != 200 or response.version != 11 or response.will_close or body != BODY:
                raise RuntimeError("unexpected status, protocol, persistence, or body")
            elapsed = time.monotonic_ns() - start
            if index >= WARMUP:
                times.append(elapsed / 1_000_000)
            time.sleep(max(0, SPACING - elapsed / 1_000_000_000))
    finally:
        connection.close()
    times.sort()
    return {
        "warmup": WARMUP, "samples": len(times), "start_spacing_ms": SPACING * 1000,
        "p50_ms": round(times[math.ceil(0.50 * len(times)) - 1], 3),
        "p99_ms": round(times[math.ceil(0.99 * len(times)) - 1], 3),
        "max_ms": round(times[-1], 3),
    }


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: hello_latency_smoke.py <built examples/hello executable>")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with socket.socket() as reservation:
        reservation.bind((LOOPBACK, 0))
        port = reservation.getsockname()[1]
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=LOOPBACK, SHANHAI_PORT=str(port))
    with subprocess.Popen([str(binary)], env=env, stdout=subprocess.DEVNULL) as server:
        try:
            deadline = time.monotonic() + 3
            while True:
                if server.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("hello server did not start on loopback")
                try:
                    with socket.create_connection((LOOPBACK, port), timeout=0.2):
                        break
                except ConnectionRefusedError:
                    time.sleep(0.025)
            print(json.dumps(measure(port)))
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait()


if __name__ == "__main__":
    main()
