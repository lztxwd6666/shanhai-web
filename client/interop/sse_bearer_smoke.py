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
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--batches", action="store_const", dest="peer_mode",
                      const="--batches", help="verify confirmed HTTPS/1.1 batches")
    mode.add_argument("--h2-batches", action="store_const", dest="peer_mode",
                      const="--h2-batches", help="verify confirmed HTTPS/2 batches")
    mode.add_argument("--h2-terminal", action="store_const", dest="peer_mode",
                      const="--h2-terminal", help="verify a terminal bodyless HTTPS/2 204")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    peer_mode = [args.peer_mode] if args.peer_mode else []
    with tempfile.TemporaryDirectory(prefix="shanhai-sse-bearer-") as directory:
        make_fixtures(Path(directory))
        subprocess.run(
            ["node", str(Path(__file__).with_name("sse_bearer_peer.mjs")),
             str(binary), directory, *peer_mode],
            check=True, timeout=15,
        )


if __name__ == "__main__":
    main()
