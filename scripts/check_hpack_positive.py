#!/usr/bin/env python3
"""Check four ordinary header blocks in both directions against system nghttp2."""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import tempfile


REQUEST = [
    (":method", "GET"), (":scheme", "https"), (":path", "/"),
    (":authority", "catalog.example"), ("accept", "application/json"),
    ("x-catalog-view", "summary"), ("x-catalog-view", "new arrivals"),
]
BLOCKS = [
    REQUEST,
    REQUEST,
    [*REQUEST[:2], (":path", "/books"), *REQUEST[3:5], ("x-catalog-view", "full")],
    [*REQUEST[:2], (":path", "/authors"), *REQUEST[3:5],
     ("accept-language", "en"), ("x-catalog-view", "summary")],
]


def run(probe, mode, values):
    command = ["moonrun", probe] if probe.suffix == ".wasm" else [probe]
    return subprocess.check_output([*command, mode, *values], text=True, timeout=5).splitlines()


def check(binary):
    binary = binary.resolve(strict=True)
    texts = ["\t".join(f"{name}={value}" for name, value in block) for block in BLOCKS]
    expected = [[list(pair) for pair in block] for block in BLOCKS]
    with tempfile.TemporaryDirectory(prefix="shanhai-hpack-positive-") as directory:
        reference = Path(directory) / "reference"
        source = Path(__file__).with_name("hpack_positive_reference.c")
        flags = subprocess.check_output(
            ["pkg-config", "--cflags", "--libs", "libnghttp2"], text=True,
        )
        subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", source,
                        *shlex.split(flags), "-o", reference], check=True)
        decoded = [json.loads(row) for row in run(binary, "decode", run(reference, "encode", texts))]
        assert decoded == expected, (decoded, expected)
        assert run(reference, "decode", run(binary, "encode", texts)) == texts
    version = subprocess.check_output(["pkg-config", "--modversion", "libnghttp2"], text=True).strip()
    print(f"4 ordered valid HPACK blocks match nghttp2 {version} in both directions; dynamic reuse verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
