#!/usr/bin/env python3
"""Validate OpenAPI JSON documents with a pinned standard validator.

Requires openapi-spec-validator==0.7.1 (CI installs this pinned tool; it is
not a Shanhai runtime dependency). With no paths, validates the checked-in
OpenAPI fixture documents under examples/openapi_fixture/. Use ``-`` to read
one document from stdin.
"""

from __future__ import annotations

import json
from pathlib import Path
import sys


def main(argv: list[str]) -> int:
    try:
        from openapi_spec_validator import validate
    except ImportError:
        print(
            "openapi_validate: install openapi-spec-validator==0.7.1",
            file=sys.stderr,
        )
        return 2
    paths = argv[1:] or sorted(
        str(path) for path in Path("examples/openapi_fixture").glob("*.json")
    )
    if not paths:
        print("openapi_validate: no documents to validate", file=sys.stderr)
        return 2
    failed = False
    for raw in paths:
        label = "<stdin>" if raw == "-" else raw
        try:
            if raw == "-":
                document = json.load(sys.stdin)
            else:
                with open(raw, encoding="utf-8") as stream:
                    document = json.load(stream)
            validate(document)
        except Exception as error:  # noqa: BLE001 - report validator diagnostics
            print(f"FAIL {label}: {type(error).__name__}: {error}", file=sys.stderr)
            failed = True
        else:
            print(f"PASS {label}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
