#!/usr/bin/env python3
"""Reproduce one serial default HTTPS body deadline on each owned loopback peer."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from client_default_loopback import make_fixtures, wait_for_json

ROOT = Path(__file__).resolve().parents[2]


def main() -> int:
    if shutil.which("moon") is None or shutil.which("node") is None:
        raise SystemExit("moon and Node are required")
    print("peer runtime:", subprocess.check_output(["node", "--version"], text=True).strip(), flush=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-body-deadline-") as directory:
        work = Path(directory)
        make_fixtures(work)
        ready = work / "ready.json"
        receipt = work / "receipt.json"
        peer = subprocess.Popen([
            "node", str(ROOT / "scripts/load/client_body_deadline_peer.cjs"),
            str(work / "server.key"), str(work / "server.pem"), str(ready), str(receipt),
        ], cwd=work)
        try:
            ports = wait_for_json(ready, peer, "body deadline fixture")
            env = {
                **os.environ,
                "SHANHAI_BODY_DEADLINE_CA": str(work / "ca.pem"),
                "SHANHAI_BODY_DEADLINE_H1": f"https://localhost:{ports['h1']}",
                "SHANHAI_BODY_DEADLINE_H2": f"https://localhost:{ports['h2']}",
            }
            subprocess.run([
                "moon", "test", "client", "--target", "native", "--frozen", "--deny-warn",
                "--filter", "default HTTPS body deadline leaves a useful recovery receipt",
            ], cwd=ROOT, env=env, check=True, timeout=180)
            # The peer writes this only after both exact three-request sequences
            # complete. A conditionally skipped test cannot pass the check.
            verified = json.loads(receipt.read_text(encoding="utf-8"))
            if set(verified) != {"http/1.1", "h2"}:
                raise SystemExit("missing an independent peer receipt")
            print("verified peer receipts:", json.dumps(verified, sort_keys=True))
            return 0
        finally:
            peer.terminate()
            try:
                peer.wait(timeout=5)
            except subprocess.TimeoutExpired:
                peer.kill()
                peer.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
