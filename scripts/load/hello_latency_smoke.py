#!/usr/bin/env python3
"""Measure paced, fixed-size HTTP exchanges on owned loopback."""
import hashlib
import http.client
import json
import math
import os
from pathlib import Path
import platform
import socket
import ssl
import subprocess
import sys
import time

LOOPBACK = "127.0.0.1"
BODY = "hello, 山海".encode()
WARMUP = 5
SAMPLES = 40
FRESH_SAMPLES = 15
SPACING = 0.05


def verified_context() -> ssl.SSLContext:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cafile="server/tls/test_fixtures/cert.pem")
    context.set_alpn_protocols(["http/1.1"])
    return context


def verified_connection(port: int, context: ssl.SSLContext) -> http.client.HTTPSConnection:
    # Verify the localhost name while dialing only numeric IPv4 loopback.
    connection = http.client.HTTPSConnection("localhost", port, timeout=2, context=context)
    connection._create_connection = lambda _, timeout, source_address: socket.create_connection(
        (LOOPBACK, port), timeout, source_address
    )
    return connection


def measure(port: int, https: bool = False) -> dict:
    times = []
    warmup, samples, body_expected = WARMUP, SAMPLES, BODY
    if https:
        connection = verified_connection(port, verified_context())
        samples, body_expected = 35, b"hello over TLS"
    else:
        connection = http.client.HTTPConnection(LOOPBACK, port, timeout=2)
    tls_info = {}
    first_socket = None
    previous_start = None
    min_spacing_ns = None
    spacing_ns = round(SPACING * 1_000_000_000)
    try:
        for index in range(warmup + samples):
            if index and connection.sock is not first_socket:
                raise RuntimeError("expected one reused HTTP connection before request")
            start = time.monotonic_ns()
            if previous_start is not None:
                delta = start - previous_start
                if delta < spacing_ns:
                    raise RuntimeError("request starts did not meet configured spacing")
                min_spacing_ns = delta if min_spacing_ns is None else min(min_spacing_ns, delta)
            previous_start = start
            connection.request("GET", "/")
            response = connection.getresponse()
            body = response.read(len(body_expected) + 1)
            if response.status != 200 or response.version != 11 or response.will_close or body != body_expected:
                raise RuntimeError("unexpected status, protocol, persistence, or body")
            elapsed = time.monotonic_ns() - start
            if index == 0:
                first_socket = connection.sock
                if first_socket is None:
                    raise RuntimeError("expected one reused HTTP connection after warm-up")
                if https:
                    tls_info = {"tls": first_socket.version(), "cipher": first_socket.cipher()[0],
                                "alpn": first_socket.selected_alpn_protocol()}
            if connection.sock is not first_socket:
                raise RuntimeError("expected one reused HTTP connection after response")
            if index >= warmup:
                times.append(elapsed / 1_000_000)
            time.sleep(max(0, SPACING - elapsed / 1_000_000_000))
    finally:
        connection.close()
    times.sort()
    return {
        **tls_info, "warmup": warmup, "samples": len(times), "start_spacing_ms": SPACING * 1000,
        "sessions": 1, "min_observed_start_spacing_ms": round(min_spacing_ns / 1_000_000, 3),
        "p50_ms": round(times[math.ceil(0.50 * len(times)) - 1], 3),
        "p99_ms": round(times[math.ceil(0.99 * len(times)) - 1], 3),
        "max_ms": round(times[-1], 3),
    }


def measure_fresh_https(port: int) -> dict:
    context = verified_context()
    timings = {"tcp_verified_tls": [], "http_response": []}
    tls_info = {}
    for _ in range(FRESH_SAMPLES):
        connection = verified_connection(port, context)
        start = time.monotonic_ns()
        try:
            connection.connect()
            handshaken = time.monotonic_ns()
            tls = connection.sock
            if tls.session_reused or tls.selected_alpn_protocol() != "http/1.1":
                raise RuntimeError("expected fresh, non-resumed TLS with HTTP/1.1 ALPN")
            info = {"alpn": tls.selected_alpn_protocol(), "tls": tls.version(),
                    "cipher": tls.cipher()[0]}
            if tls_info and info != tls_info:
                raise RuntimeError("negotiated TLS parameters changed between samples")
            tls_info = info
            request_start = time.monotonic_ns()
            connection.request("GET", "/")
            response = connection.getresponse()
            expected = b"hello over TLS"
            body = response.read(len(expected) + 1)
            finished = time.monotonic_ns()
            if (response.status != 200 or response.version != 11 or response.will_close
                    or body != expected or connection.sock is not tls):
                raise RuntimeError("unexpected response or replacement TLS connection")
            timings["tcp_verified_tls"].append(handshaken - start)
            timings["http_response"].append(finished - request_start)
        finally:
            connection.close()
        time.sleep(max(0, SPACING - (time.monotonic_ns() - start) / 1_000_000_000))

    def summary(samples):
        ordered = sorted(samples)
        return {"median_ms": round(ordered[len(ordered) // 2] / 1_000_000, 3),
                "max_ms": round(ordered[-1] / 1_000_000, 3)}

    return {**tls_info, "session_reused": False, "samples": FRESH_SAMPLES,
            "start_spacing_ms": SPACING * 1000,
            **{phase: summary(samples) for phase, samples in timings.items()}}


def provenance(binary: Path) -> dict:
    digest = hashlib.sha256()
    with binary.open("rb") as executable:
        for chunk in iter(lambda: executable.read(1024 * 1024), b""):
            digest.update(chunk)
    return {
        "executable_sha256": digest.hexdigest(),
        "python_implementation": platform.python_implementation(),
        "python_version": platform.python_version(),
        "kernel_release": platform.release(),
        "machine": platform.machine(),
    }


def main() -> None:
    if len(sys.argv) != 2 and not (
        len(sys.argv) == 3 and sys.argv[2] in ("--https", "--https-fresh", "--https-h2", "--https-paired")
    ):
        raise SystemExit("usage: hello_latency_smoke.py <built executable> [--https | --https-fresh | --https-h2 | --https-paired]")
    mode = sys.argv[2] if len(sys.argv) == 3 else ""
    binary = Path(sys.argv[1]).resolve(strict=True)
    metadata = provenance(binary)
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
            if mode == "--https-fresh":
                report = measure_fresh_https(port)
            elif mode in ("--https-h2", "--https-paired"):
                name = "hello_https_paired.cjs" if mode == "--https-paired" else "hello_h2_latency.cjs"
                helper = Path(__file__).with_name(name).resolve()
                exchange = subprocess.run(
                    ["node", str(helper), str(port)], check=True, timeout=10,
                    stdout=subprocess.PIPE, text=True,
                )
                report = json.loads(exchange.stdout)
            else:
                report = measure(port, mode == "--https")
            print(json.dumps({**report, "provenance": metadata}))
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
