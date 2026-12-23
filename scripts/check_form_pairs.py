#!/usr/bin/env python3
"""Compare eight ordinary form/query rows with Python's standard library."""
import argparse
import json
from pathlib import Path
import subprocess
from urllib.parse import parse_qsl, urlencode


ROWS = (
    [("q", "catalog")],
    [("tag", "science"), ("sort", "name"), ("tag", "history")],
    [("author", ""), ("title", "Café & Tea"), ("edition", "")],
    [("title", "東京"), ("title", "山海"), ("title", "🌿 Field Guide")],
    [("title", "C++"), ("ref", "100%"), ("note", "x=y&z")],
    [("sort by", "publication date"), ("key+label", "A B+C")],
    [("note", ""), ("note", "literal=%26"), ("note", ""), ("title", "René")],
    [("分類", "é / 🌊"), ("name", "A?B#C"), ("分類", "東京 + café")],
)


def oracle(wire):
    return [list(pair) for pair in parse_qsl(
        wire, keep_blank_values=True, strict_parsing=True, errors="strict",
    )]


def check(binary):
    wires = [urlencode(row) for row in ROWS]
    result = subprocess.run(
        [str(binary.resolve(strict=True)), *wires],
        check=True, capture_output=True, text=True, timeout=5,
    )
    decoded = result.stdout.splitlines()
    assert len(decoded) == len(ROWS), decoded
    for index, (raw, wire, original) in enumerate(zip(decoded, wires, ROWS), 1):
        expected = oracle(wire)
        assert expected == [list(pair) for pair in original], index
        row = json.loads(raw)
        assert row["query"] == expected, (index, "query", row["query"], expected)
        assert row["form"] == expected, (index, "form", row["form"], expected)
        assert oracle(row["reverse"]) == expected, (index, "reverse", row["reverse"], expected)
    print(f"{len(ROWS)} valid rows: query and form pairs and reverse query encoding match Python")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary)
