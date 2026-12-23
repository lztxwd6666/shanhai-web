#!/usr/bin/env python3
"""Compare five ordinary preference Set-Cookie fields with Python stdlib."""
import argparse
from http.cookies import SimpleCookie
import json
from pathlib import Path
import subprocess


COOKIES = (
    "view=compact; Path=/catalog",
    "language=en; pAtH=/; mAx-AgE=3600; sAmEsItE=lax",
    "density=comfortable; Path=/catalog; Domain=catalog.example; Secure; SameSite=None",
    "palette=dark; Path=/settings; Expires=Wed, 09 Jun 2027 10:18:14 GMT; HttpOnly; SameSite=Strict",
    "sort=title; Path=/catalog; Max-Age=86400; Secure; HttpOnly",
)


def oracle(wire):
    parsed = SimpleCookie()
    parsed.load(wire)
    cookie, = parsed.values()
    return {
        "name": cookie.key,
        "value": cookie.value,
        "path": cookie["path"] or None,
        "domain": cookie["domain"] or None,
        "expires": cookie["expires"] or None,
        "max_age": str(int(cookie["max-age"])) if cookie["max-age"] else None,
        "secure": bool(cookie["secure"]),
        "http_only": bool(cookie["httponly"]),
        "same_site": cookie["samesite"].capitalize() if cookie["samesite"] else None,
    }


def check(binary):
    result = subprocess.check_output(
        [str(binary.resolve(strict=True)), *COOKIES], timeout=5, text=True,
    )
    rows = [json.loads(line) for line in result.splitlines()]
    assert len(rows) == len(COOKIES)
    for index, (wire, row) in enumerate(zip(COOKIES, rows), 1):
        expected = oracle(wire)
        assert row["fields"] == expected, (index, row["fields"], expected)
        assert oracle(row["serialized"]) == expected, (index, row["serialized"], expected)
    print(f"{len(rows)} valid Set-Cookie fields match Python before and after Shanhai serialization")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
