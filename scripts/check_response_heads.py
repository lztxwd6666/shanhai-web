#!/usr/bin/env python3
"""Compare six ordinary HTTP response heads with the Python standard library."""
import argparse
import http.client
import io
import json
from pathlib import Path
import subprocess


ROWS = (
    ("HTTP/1.1 200 OK", (
        ("Link", " </catalog?page=2>; rel=\"next\""),
        ("Content-Type", " application/json"),
        ("lInk", " </catalog?page=1>; rel=\"prev\""),
        ("Content-Length", " 2"),
    ), b"{}"),
    ("HTTP/1.1 201 Created", (
        ("Location", " /catalog/items/42"),
        ("Set-Cookie", " view=compact; Path=/catalog"),
        ("Content-Length", " 0"),
        ("Set-Cookie", " language=en; Path=/"),
    ), b""),
    ("HTTP/1.1 204 No Content", (("X-Request-Note", " saved"),), b""),
    ("HTTP/1.1 304 Not Modified", (
        ("ETag", ' W/"catalog-v1"'),
        ("Vary", " Accept-Encoding"),
    ), b""),
    ("HTTP/1.1 206 Partial Content", (
        ("Content-Type", " text/plain"),
        ("Content-Range", " bytes 0-4/12"),
        ("Accept-Ranges", " bytes"),
        ("Content-Length", " 5"),
    ), b"Guide"),
    ("HTTP/1.0 200 OK", (
        ("X-Display-Label", " \t Catalog  Summary \t"),
        ("X-Optional-Note", ""),
        ("Content-Length", " 0"),
    ), b""),
)


class InMemorySocket:
    def __init__(self, data):
        self.stream = io.BytesIO(data)

    def makefile(self, mode):
        assert mode == "rb"
        return self.stream


def oracle(wire):
    source = InMemorySocket(wire)
    response = http.client.HTTPResponse(source)
    try:
        response.begin()
        return {
            "version": response.version,
            "status": response.status,
            "fields": [[name.lower(), value.strip(" \t")] for name, value in response.headers.raw_items()],
            "used": source.stream.tell(),
        }
    finally:
        response.close()


def check(binary):
    wires = [
        ("\r\n".join([line, *(name + ":" + value for name, value in fields)]) + "\r\n\r\n").encode("ascii") + payload
        for line, fields, payload in ROWS
    ]
    result = subprocess.check_output(
        [str(binary.resolve(strict=True)), *[wire.decode("ascii") for wire in wires]],
        timeout=5, text=True,
    )
    decoded = [json.loads(row) for row in result.splitlines()]
    expected = [oracle(wire) for wire in wires]
    assert decoded == expected, (decoded, expected)
    print(f"{len(ROWS)} valid HTTP response heads match Python version, status, ordered fields and boundary")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
