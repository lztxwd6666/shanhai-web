"""Verify compression, CORS, or wire metrics on an owned middleware demo listener."""

import argparse
import gzip
import http.client
import io
import os
from pathlib import Path
import socket
import subprocess
import time

EXPECTED = "Shanhai catalog: 山海 books\n".encode("utf-8") * 32
ETAG = '"catalog-v1"'


def header_tokens(reply, name):
    return {
        token.strip().lower()
        for value in reply.headers.get_all(name, [])
        for token in value.split(",")
    }


def check(port, coding):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", "/catalog", headers={"Accept-Encoding": coding})
        with conn.getresponse() as reply:
            assert reply.status == 200 and reply.version == 11, (coding, reply.status)
            length = reply.headers.get_all("Content-Length", [])
            assert len(length) == 1 and length[0].isdigit(), (coding, length)
            assert reply.getheader("Transfer-Encoding") is None, coding
            vary = header_tokens(reply, "Vary")
            assert "accept-encoding" in vary, (coding, vary)
            body = reply.read(4097)
            assert int(length[0]) == len(body) <= 4096, (coding, length)
            if coding == "gzip":
                assert reply.getheader("Content-Encoding") == "gzip"
                assert reply.getheader("ETag") == f"W/{ETAG}"
                with gzip.GzipFile(fileobj=io.BytesIO(body)) as decoded:
                    assert decoded.read(len(EXPECTED) + 1) == EXPECTED
            else:
                assert reply.getheader("Content-Encoding") is None
                assert reply.getheader("ETag") == ETAG
                assert body == EXPECTED
        for method in ("GET", "HEAD"):
            conn.request(method, "/catalog", headers={
                "Accept-Encoding": coding,
                "If-None-Match": f"W/{ETAG}" if coding == "gzip" else ETAG,
            })
            with conn.getresponse() as reply:
                assert reply.status == 304, (coding, method, reply.status)
                assert reply.getheader("ETag") == (f"W/{ETAG}" if coding == "gzip" else ETAG)
                assert "accept-encoding" in header_tokens(reply, "Vary")
                assert reply.getheader("Content-Length") is None
                assert reply.getheader("Transfer-Encoding") is None
                assert reply.read() == b""
    finally:
        conn.close()


def check_ranges(port):
    target = "/assets/guide.txt"
    expected = b"Shanhai guide: collect and read.\n" * 32
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", target, headers={"Accept-Encoding": "identity"})
        with conn.getresponse() as reply:
            assert reply.status == 200
            assert reply.getheader("Content-Encoding") is None
            assert reply.getheader("Accept-Ranges") == "bytes"
            assert reply.read() == expected
        conn.request("GET", target, headers={"Accept-Encoding": "gzip"})
        with conn.getresponse() as reply:
            assert reply.status == 200
            assert reply.getheader("Content-Encoding") == "gzip"
            assert reply.getheader("Accept-Ranges") is None
            assert gzip.decompress(reply.read()) == expected
        conn.request("GET", target, headers={"Accept-Encoding": "identity", "Range": "bytes=0-4"})
        with conn.getresponse() as reply:
            assert reply.status == 206
            assert reply.getheader("Content-Encoding") is None
            assert reply.getheader("Accept-Ranges") == "bytes"
            assert reply.getheader("Content-Range") == f"bytes 0-4/{len(expected)}"
            assert reply.read() == expected[:5]
    finally:
        conn.close()


def check_cors(port, *, preflight):
    origin = "https://catalog.example"
    exchanges = (
        ("OPTIONS", {
            "Origin": origin,
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "X-Catalog-View",
        }),
        ("GET", {"Origin": origin, "X-Catalog-View": "summary"}),
        ("GET", {}),
    )
    for method, headers in exchanges[:1] if preflight else exchanges[1:]:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request(method, "/catalog", headers=headers)
            with conn.getresponse() as reply:
                assert reply.version == 11, reply.version
                assert "origin" in header_tokens(reply, "Vary"), (method, reply.headers)
                assert reply.getheader("Access-Control-Allow-Credentials") is None
                assert reply.getheader("Access-Control-Allow-Origin") == (
                    "*" if "Origin" in headers else None
                ), (method, reply.headers)
                if method == "OPTIONS":
                    assert reply.status == 204, reply.status
                    assert "get" in header_tokens(reply, "Access-Control-Allow-Methods")
                    assert reply.getheader("Access-Control-Allow-Headers") == "*"
                    assert reply.getheader("Access-Control-Max-Age") == "86400"
                else:
                    assert reply.status == 200, reply.status
                    assert reply.read(len(EXPECTED) + 1) == EXPECTED
                    assert reply.getheader("Access-Control-Allow-Methods") is None
                    assert reply.getheader("Access-Control-Max-Age") is None
        finally:
            conn.close()


def check_wire_metrics(server, port):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        wait_for_first_request(server, conn.connect)
        conn.request("GET", "/")
        with conn.getresponse() as reply:
            assert reply.status == 200 and reply.version == 11
            assert reply.read(128) == "山海 middleware demo".encode()
        original = conn.sock
        assert original is not None, "expected a keep-alive connection"
        conn.request("GET", "/not-a-route")
        with conn.getresponse() as reply:
            assert reply.status == 404 and reply.version == 11
            assert len(reply.read(4097)) <= 4096
        assert conn.sock is original
        conn.request("GET", "/metrics")
        with conn.getresponse() as reply:
            assert reply.status == 200 and reply.version == 11
            assert reply.getheader("Content-Type") == "text/plain; version=0.0.4; charset=utf-8"
            body = reply.read(16385)
        assert conn.sock is original and len(body) <= 16384
        lines = body.decode("utf-8").splitlines()
        for family, suffix in (
            ("shanhai_wire_requests_total", ',outcome="completed"'),
            ("shanhai_requests_total", ""),
        ):
            observed = sorted(line for line in lines if line.startswith(family + "{"))
            expected = [
                f'{family}{{method="GET",status="{status}"{suffix}}} 1'
                for status in ("2xx", "4xx")
            ]
            assert observed == expected, (family, observed)
    finally:
        conn.close()


def wait_for_first_request(server, first):
    deadline = time.monotonic() + 5
    while server.poll() is None:
        try:
            first()
            return
        except ConnectionRefusedError:
            if time.monotonic() >= deadline:
                break
            time.sleep(0.05)
    raise RuntimeError("middleware demo did not start on the loopback port")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("demo", type=Path, help="built middleware example native binary")
    focus = parser.add_mutually_exclusive_group()
    focus.add_argument("--cors", action="store_true",
                        help="verify ordinary preflight and cross-origin catalog GETs")
    focus.add_argument("--wire-metrics", action="store_true",
                       help="verify separate dispatch and wire counters on loopback")
    args = parser.parse_args()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    env = {key: val for key, val in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen(
        [str(args.demo.resolve(strict=True))], env=env, stdout=subprocess.DEVNULL,
    )
    try:
        if args.wire_metrics:
            check_wire_metrics(server, port)
        elif args.cors:
            wait_for_first_request(server, lambda: check_cors(port, preflight=True))
            check_cors(port, preflight=False)
        else:
            wait_for_first_request(server, lambda: check(port, "identity"))
            check(port, "gzip")
            check_ranges(port)
    finally:
        server.terminate()
        try:
            server.wait(timeout=2)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait(timeout=2)
    if args.wire_metrics:
        print("middleware demo: verified dispatch and wire counters for completed 200 and 404")
    elif args.cors:
        print("middleware demo: verified CORS preflight and both catalog GETs")
    else:
        print("middleware demo: verified identity and gzip bodies, framing, Vary, ETag, and identity byte ranges")


if __name__ == "__main__":
    main()
