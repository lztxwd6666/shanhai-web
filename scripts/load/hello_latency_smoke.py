#!/usr/bin/env python3
"""Measure a paced, fixed-size HTTP/1.1 loopback exchange with examples/hello."""
import http.client
import json
import math
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import time

LOOPBACK = "127.0.0.1"
BODY = "hello, 山海".encode()
WARMUP = 5
SAMPLES = 40
SPACING = 0.05


def measure(port: int, https: bool = False) -> dict:
    times = []
    warmup, samples, body_expected = WARMUP, SAMPLES, BODY
    if https:
        # The fixture certificate names localhost; the socket still dials
        # only numeric IPv4 loopback without DNS resolution.
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cafile="server/tls/test_fixtures/cert.pem")
        context.set_alpn_protocols(["http/1.1"])
        connection = http.client.HTTPSConnection("localhost", port, timeout=2, context=context)
        connection._create_connection = lambda _, timeout, source_address: socket.create_connection(
            (LOOPBACK, port), timeout, source_address
        )
        samples, body_expected = 35, b"hello over TLS"
    else:
        connection = http.client.HTTPConnection(LOOPBACK, port, timeout=2)
    tls_info = {}
    first_socket = None
    try:
        for index in range(warmup + samples):
            start = time.monotonic_ns()
            connection.request("GET", "/")
            response = connection.getresponse()
            body = response.read(len(body_expected) + 1)
            if response.status != 200 or response.version != 11 or response.will_close or body != body_expected:
                raise RuntimeError("unexpected status, protocol, persistence, or body")
            elapsed = time.monotonic_ns() - start
            if https and index == 0:
                first_socket = connection.sock
                tls_info = {"tls": first_socket.version(), "cipher": first_socket.cipher()[0],
                            "alpn": first_socket.selected_alpn_protocol()}
            if https and connection.sock is not first_socket:
                raise RuntimeError("expected one reused TLS connection")
            if index >= warmup:
                times.append(elapsed / 1_000_000)
            time.sleep(max(0, SPACING - elapsed / 1_000_000_000))
    finally:
        connection.close()
    times.sort()
    return {
        **tls_info, "warmup": warmup, "samples": len(times), "start_spacing_ms": SPACING * 1000,
        "p50_ms": round(times[math.ceil(0.50 * len(times)) - 1], 3),
        "p99_ms": round(times[math.ceil(0.99 * len(times)) - 1], 3),
        "max_ms": round(times[-1], 3),
    }


def main() -> None:
    if len(sys.argv) != 2 and not (len(sys.argv) == 3 and sys.argv[2] == "--https"):
        raise SystemExit("usage: hello_latency_smoke.py <built executable> [--https]")
    https = len(sys.argv) == 3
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
                    raise RuntimeError("example server did not start on loopback")
                try:
                    with socket.create_connection((LOOPBACK, port), timeout=0.2):
                        break
                except ConnectionRefusedError:
                    time.sleep(0.025)
            print(json.dumps(measure(port, https)))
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
