#!/usr/bin/env python3
"""Compare six ordinary HTTP request heads with the Python standard library."""
import argparse
from http.server import BaseHTTPRequestHandler
import io
import json
from pathlib import Path
import subprocess


FORM = b"title=Caf%C3%A9+%26+Tea"
ROWS = (
    ("GET /catalog?tag=new&tag=tea HTTP/1.1", (
        ("Host", "catalog.example"),
        ("Accept", "application/json"),
        ("Accept-Language", "en"),
        ("aCcept", "text/plain;q=0.5"),
    ), b""),
    ("GET /books/Caf%C3%A9%20%2B%20Tea?q=C%2B%2B HTTP/1.1", (
        ("Host", "catalog.example:8080"),
        ("X-Display-Label", " \t Travel  Books \t"),
        ("X-Optional-Label", ""),
    ), b""),
    ("POST /catalog/suggestions?source=browser HTTP/1.1", (
        ("Host", "catalog.example"),
        ("Content-Type", "application/x-www-form-urlencoded"),
        ("Content-Length", str(len(FORM))),
    ), FORM),
    ("OPTIONS /catalog HTTP/1.1", (
        ("Host", "catalog.example"),
        ("Origin", "https://shop.example"),
        ("Access-Control-Request-Method", "GET"),
    ), b""),
    ("HEAD /catalog/guide.txt HTTP/1.1", (
        ("Host", "catalog.example"),
        ("If-None-Match", '\"edition-2\"'),
    ), b""),
    ("GET /status HTTP/1.0", (("Host", "catalog.example"),), b""),
)


class MemoryRequest(BaseHTTPRequestHandler):
    def __init__(self, wire):
        self.rfile = io.BytesIO(wire)
        self.raw_requestline = self.rfile.readline()
        assert self.parse_request()

    def send_error(self, code, *args, **kwargs):
        raise AssertionError(f"Python rejected a valid fixture with {code}")


def oracle(wire):
    request = MemoryRequest(wire)
    return {
        "version": {"HTTP/1.0": 10, "HTTP/1.1": 11}[request.request_version],
        "method": request.command,
        "target": request.path,
        "fields": [[name.lower(), value.strip(" \t")] for name, value in request.headers.raw_items()],
        "used": request.rfile.tell(),
    }


def check(binary):
    wires = [
        ("\r\n".join([line, *(name + ": " + value for name, value in fields)]) + "\r\n\r\n").encode("ascii") + payload
        for line, fields, payload in ROWS
    ]
    result = subprocess.check_output(
        [str(binary.resolve(strict=True)), "--request", *[wire.decode("ascii") for wire in wires]],
        timeout=5, text=True,
    )
    decoded = [json.loads(row) for row in result.splitlines()]
    expected = [oracle(wire) for wire in wires]
    assert decoded == expected, (decoded, expected)
    print(f"{len(ROWS)} valid HTTP request heads match Python method, target, version, ordered fields and boundary")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
