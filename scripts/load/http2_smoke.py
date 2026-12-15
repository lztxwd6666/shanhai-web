#!/usr/bin/env python3
"""End-to-end HTTP/2 check with a real client stack.

Two clients are used so a bug in one does not hide a protocol bug:

  * `h2` (the hyper-h2 Python package) for cleartext prior-knowledge h2c, with
    strict protocol validation and settings/HPACK handled by an independent
    implementation;
  * `curl --http2` for the TLS + ALPN path, which is what a browser does.

Both target the `examples/https` binary (or `examples/hello` for h2c).
Exit status is 0 only if every request round-trips correctly.
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import socket
import ssl
import subprocess
import sys
import time

import h2.config
import h2.connection
import h2.events


def wait_for_port(host: str, port: int, deadline_s: float = 10.0) -> None:
    end = time.monotonic() + deadline_s
    while time.monotonic() < end:
        try:
            with socket.create_connection((host, port), timeout=0.5):
                return
        except OSError:
            time.sleep(0.05)
    raise SystemExit(f"server did not listen on {host}:{port}")


def h2c_get(host: str, port: int, path: str, method: str = "GET") -> tuple[int, bytes, dict]:
    """One request over cleartext prior knowledge, with hyper-h2 validating."""
    config = h2.config.H2Configuration(client_side=True, header_encoding="utf-8")
    conn = h2.connection.H2Connection(config=config)
    sock = socket.create_connection((host, port), timeout=5)
    try:
        conn.initiate_connection()
        sock.sendall(conn.data_to_send())
        conn.send_headers(
            1,
            [(":method", method), (":scheme", "http"), (":authority", f"{host}:{port}"),
             (":path", path)],
            end_stream=True,
        )
        sock.sendall(conn.data_to_send())

        status = None
        body = bytearray()
        headers = {}
        while True:
            data = sock.recv(65535)
            if not data:
                raise SystemExit("server closed before the response completed")
            for event in conn.receive_data(data):
                if isinstance(event, h2.events.ResponseReceived):
                    headers = {k: v for k, v in event.headers}
                    status = int(headers.get(":status", "0"))
                elif isinstance(event, h2.events.DataReceived):
                    body.extend(event.data)
                    conn.acknowledge_received_data(
                        event.flow_controlled_length, event.stream_id
                    )
                elif isinstance(event, h2.events.StreamEnded):
                    sock.sendall(conn.data_to_send())
                    return status or 0, bytes(body), headers
                elif isinstance(event, h2.events.ConnectionTerminated):
                    raise SystemExit(f"connection terminated: {event.error_code}")
            sock.sendall(conn.data_to_send())
    finally:
        sock.close()


def curl_h2(url: str, insecure: bool) -> tuple[int, dict, bytes]:
    args = ["curl", "--http2", "--silent", "-D", "-", url]
    if insecure:
        args.insert(2, "-k")
    result = subprocess.run(args, capture_output=True, timeout=15)
    if result.returncode != 0:
        raise SystemExit(f"curl failed: {result.stderr.decode()}")
    raw = result.stdout.decode("latin-1")
    head, _, body = raw.partition("\r\n\r\n")
    lines = head.split("\r\n")
    proto, status_line = lines[0].split(" ", 1)
    status = int(status_line.split(" ")[0])
    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    return status, {"proto": proto, **headers}, body.encode("latin-1")


def check_http11(host: str, port: int) -> None:
    # Reuse one real client connection. A body incorrectly sent after HEAD
    # would also corrupt the next response on that connection.
    client = http.client.HTTPConnection(host, port, timeout=5)
    try:
        def request(verb: str, target: str) -> tuple[int, http.client.HTTPMessage, bytes]:
            client.request(verb, target)
            response = client.getresponse()
            return response.status, response.headers, response.read()

        status, head, body = request("HEAD", "/")
        assert status == 200 and body == b"", (status, body)
        size = head.get("Content-Length")

        target = f"http://{host}:{port}?next=/users/42"
        status, _, body = request("GET", target)
        assert status == 200 and body.startswith(b"hello"), (status, body)
        assert size == str(len(body)), (size, len(body))

        status, head, body = request("OPTIONS", "*")
        assert status == 204 and head.get("Allow") is None and body == b"", (status, head, body)
        status, head, body = request("OPTIONS", "/users/42")
        allowed = {value.strip() for value in (head.get("Allow") or "").split(",")}
        assert status == 204 and {"GET", "HEAD", "OPTIONS"} <= allowed and body == b"", (status, allowed, body)
        print("http1.1 smoke: HEAD framing, absolute targets and OPTIONS scope passed")
    finally:
        client.close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--h2c-binary", required=True)
    parser.add_argument("--https-binary", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    if not __debug__:
        raise SystemExit("Smoke checks require Python assertions (do not use -O)")
    args = parser.parse_args()

    failures: list[str] = []

    # --- Cleartext prior knowledge (h2c) against the hello example. ----------
    port = free_port(args.host)
    env = dict(os.environ, SHANHAI_HOST=args.host, SHANHAI_PORT=str(port))
    server = subprocess.Popen([args.h2c_binary], env=env, stdout=subprocess.DEVNULL)
    try:
        wait_for_port(args.host, port)
        check_http11(args.host, port)
        status, body, headers = h2c_get(args.host, port, "/")
        print(f"h2c GET / -> {status} {body[:40]!r}")
        if status != 200:
            failures.append(f"h2c GET / status {status}")
        if b"hello" not in body:
            failures.append(f"h2c GET / body {body[:60]!r}")

        status, body, headers = h2c_get(args.host, port, "/users/42")
        print(f"h2c GET /users/42 -> {status} {body[:60]!r}")
        if status != 200 or b'"id"' not in body:
            failures.append(f"h2c GET /users/42 {status} {body[:60]!r}")

        status, body, _ = h2c_get(args.host, port, "/missing")
        print(f"h2c GET /missing -> {status}")
        if status != 404:
            failures.append(f"h2c GET /missing status {status}")
    finally:
        server.terminate()
        server.wait(timeout=5)

    # --- TLS + ALPN (curl --http2) against the https example. ----------------
    port = free_port(args.host)
    env = dict(os.environ, SHANHAI_HOST=args.host, SHANHAI_PORT=str(port))
    server = subprocess.Popen([args.https_binary], env=env, stdout=subprocess.DEVNULL)
    try:
        wait_for_port(args.host, port)
        status, headers, body = curl_h2(f"https://{args.host}:{port}/", insecure=True)
        print(f"tls h2 GET / -> {headers.get('proto')} {status}")
        if headers.get("proto") != "HTTP/2":
            failures.append(f"curl did not negotiate HTTP/2: {headers.get('proto')}")
        if status != 200:
            failures.append(f"tls GET / status {status}")
    finally:
        server.terminate()
        server.wait(timeout=5)

    if failures:
        for line in failures:
            print(f"FAIL: {line}", file=sys.stderr)
        return 1
    print("http2 smoke: ok")
    return 0


def free_port(host: str) -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return sock.getsockname()[1]


if __name__ == "__main__":
    raise SystemExit(main())
