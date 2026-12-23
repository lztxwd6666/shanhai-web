#!/usr/bin/env python3
"""Compare five valid complete HTTP chunked bodies with Python's standard library."""
import argparse
import http.client
import io
import json
from pathlib import Path
import subprocess


CASES = (
    ([], None, False),
    ([(b"Guide", "")], None, False),
    ([("Café ".encode(), ""), ("東京\n".encode(), ""), ("🌿".encode(), "")], None, False),
    ([(b"catalog-v2", ";part=first"), (b" summary\r\n", "")], None, True),
    ([(b"release notes\r\n", "")], b"X-Catalog-Label: complete\r\n", False),
)
HEAD = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n"
FOLLOWING = b"HTTP/1.1 204 No Content\r\n\r\n"


class ObservableBuffer(io.BytesIO):
    def close(self):
        # HTTPResponse closes its reader at message completion; its owner
        # still checks the bytes left after that exact point.
        pass


class InMemorySocket:
    def __init__(self, data):
        self.stream = ObservableBuffer(data)

    def makefile(self, mode):
        assert mode == "rb"
        return self.stream


def encode(chunks, trailer, uppercase):
    body = b"".join(
        (format(len(data), "X" if uppercase else "x") + ext).encode("ascii")
        + b"\r\n" + data + b"\r\n"
        for data, ext in chunks
    )
    return body + b"0\r\n" + (trailer or b"") + b"\r\n"


def oracle(body, trailer):
    fields = b"Trailer: X-Catalog-Label\r\n" if trailer else b""
    head = HEAD + fields + b"\r\n"
    source = InMemorySocket(head + body + FOLLOWING)
    response = http.client.HTTPResponse(source)
    response.begin()
    assert response.status == 200 and response.chunked
    decoded = response.read(256)
    used = source.stream.tell() - len(head)
    assert source.stream.read() == FOLLOWING
    response.close()
    return {"body": decoded.decode("utf-8"), "used": used}


def check(binary):
    bodies = [encode(*case) for case in CASES]
    expected = [oracle(body, case[1]) for body, case in zip(bodies, CASES)]
    assert expected == [
        {"body": b"".join(data for data, _ in case[0]).decode("utf-8"), "used": len(body)}
        for body, case in zip(bodies, CASES)
    ]
    result = subprocess.check_output(
        [str(binary.resolve(strict=True)),
         *[(body + FOLLOWING).decode("utf-8") for body in bodies]],
        timeout=5, text=True,
    )
    actual = [json.loads(row) for row in result.splitlines()]
    assert actual == expected, (actual, expected)
    print(f"{len(CASES)} valid chunked bodies match Python exact payload and terminal boundary")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
