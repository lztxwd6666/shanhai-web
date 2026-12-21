"""Verify embedded-resource conditional ranges against the native demo."""

import argparse
import http.client
import os
from pathlib import Path
import re
import socket
import subprocess
import time


def fetch(port, limit, headers=None):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        client.request("GET", "/assets/app.css", headers=headers or {})
        with client.getresponse() as response:
            return (
                response.status,
                response.getheader("ETag"),
                response.getheader("Content-Range"),
                response.getheader("Content-Length"),
                response.read(limit + 1),
            )
    finally:
        client.close()


def wait_for_asset(server, port, length):
    deadline = time.monotonic() + 5
    while server.poll() is None:
        try:
            return fetch(port, length)
        except ConnectionRefusedError:
            if time.monotonic() >= deadline:
                break
            time.sleep(0.05)
    raise RuntimeError("resource demo did not start on its loopback port")


def verify(server, port, expected):
    status, tag, content_range, length, body = wait_for_asset(
        server, port, len(expected)
    )
    if not tag or not re.fullmatch(r'"[\x21\x23-\x7e]+"', tag):
        raise AssertionError(f"expected a strong ETag, got {tag!r}")
    full = (200, tag, None, str(len(expected)), expected)
    if (status, tag, content_range, length, body) != full:
        raise AssertionError("baseline GET did not return the exact embedded asset")

    headers = {"Range": "bytes=0-3", "If-Range": tag}
    partial = (206, tag, f"bytes 0-3/{len(expected)}", "4", expected[:4])
    actual = fetch(port, len(expected), headers)
    if actual != partial:
        raise AssertionError(f"matching If-Range did not return exact 206: {actual!r}")

    headers["If-Range"] = '"previous-edition"'
    if tag == headers["If-Range"]:
        raise AssertionError("fixture stale tag must differ from current tag")
    actual = fetch(port, len(expected), headers)
    if actual != full:
        raise AssertionError(f"nonmatching If-Range did not return exact 200: {actual!r}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("demo", type=Path, help="built resource_demo native executable")
    args = parser.parse_args()
    expected = (Path(__file__).parent / "assets/app.css").read_bytes()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]

    env = {key: val for key, val in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen(
        [str(args.demo.resolve(strict=True))],
        env=env,
        stdout=subprocess.DEVNULL,
    )
    try:
        verify(server, port, expected)
    finally:
        server.terminate()
        try:
            server.wait(timeout=2)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait(timeout=2)
    print("verified resource_demo over HTTP/1.1: full GET, matching 206, stale 200")


if __name__ == "__main__":
    main()
