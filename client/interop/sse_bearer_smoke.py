#!/usr/bin/env python3
"""Authenticate two finite SSE calls against an owned Node HTTPS peer."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/load"))
from client_default_loopback import make_fixtures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--batches", action="store_true",
                        help="verify a single caller-confirmed batch sequence")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-sse-bearer-") as directory:
        make_fixtures(Path(directory))
        subprocess.run(
            ["node", str(Path(__file__).with_name("sse_bearer_peer.mjs")),
             str(binary), directory, *(["--batches"] if args.batches else [])],
            check=True, timeout=15,
        )


if __name__ == "__main__":
    main()
