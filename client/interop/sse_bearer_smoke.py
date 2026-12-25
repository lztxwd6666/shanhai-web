#!/usr/bin/env python3
"""Verify explicit SSE resumes, bounded batches or subscriptions against owned Node TLS peers."""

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
    mode.add_argument("--h2-checkpoint-limit", action="store_const", dest="peer_mode",
                      const="--h2-checkpoint-limit", help="verify an unresumable checkpoint is not confirmed")
    mode.add_argument("--subscribe", action="store_const", dest="peer_mode",
                      const="--subscribe", help="verify bounded SSE reconnect over H1 and H2")
    mode.add_argument("--manual-resume", action="store_const", dest="peer_mode",
                      const="--manual-resume", help="verify explicit UTF-8 cursor retention and reset over H1/H2")
    mode.add_argument("--subscribe-drain", action="store_const", dest="peer_mode",
                      const="--subscribe-drain", help="verify a graceful h2 drain before SSE admission")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    peer_mode = [args.peer_mode] if args.peer_mode else []
    with tempfile.TemporaryDirectory(prefix="shanhai-sse-bearer-") as directory:
        make_fixtures(Path(directory))
        script = {"--subscribe": "sse_subscribe_peer.mjs",
                  "--manual-resume": "sse_manual_resume_peer.mjs",
                  "--subscribe-drain": "sse_subscription_drain.mjs"}.get(args.peer_mode, "sse_bearer_peer.mjs")
        subprocess.run(
            ["node", str(Path(__file__).with_name(script)), str(binary), directory, *peer_mode],
            check=True, timeout=35 if args.peer_mode == "--subscribe-drain" else 15,
        )


if __name__ == "__main__":
    main()
