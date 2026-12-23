#!/usr/bin/env python3
"""Verify and record one bounded same-origin HTTPS/2 and HTTP/3 observation."""
import hashlib
import json
import os
from pathlib import Path
import platform
import select
import shlex
import subprocess
import tempfile
import time

from h3_restart_certificate import BINARY, prepare
from h3_smoke import HOST, SERVER_NAME


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def run(binary, library, work):
    fixture = work / "fixture"
    leaf = prepare(fixture)
    probe = work / "probe"
    source = Path(__file__).with_name("h23_paired_probe.c")
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libcurl"], text=True)
    subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", str(source),
                    *shlex.split(flags), "-o", str(probe)], check=True)
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST,
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_DISCOVERY_DEMO="1")
    with subprocess.Popen(
        [binary], cwd=fixture, env=env, stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    ) as server:
        try:
            if not select.select([server.stderr], [], [], 5)[0]:
                raise RuntimeError("managed combined loopback listener did not report readiness")
            key, _, raw_port = server.stderr.readline().strip().partition(b"=")
            if key != b"combined HTTPS/H3 ready port" or not raw_port.isdigit():
                raise RuntimeError("invalid managed listener readiness: " + repr(key))
            port = int(raw_port)
            if not 0 < port <= 65535:
                raise RuntimeError("invalid actual loopback port")
            output = subprocess.check_output([
                probe, f"https://{SERVER_NAME}:{port}/", fixture / "ca.pem",
                f"{SERVER_NAME}:{port}:{HOST}",
            ], timeout=20, text=True)
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)
    runtime, *rows = output.splitlines()
    if len(rows) != 18:
        raise RuntimeError("expected 2 warmups and 16 timed requests")
    observations = [list(map(int, line.split())) for line in rows]
    return {
        "observed_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "source": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "kernel": platform.release(),
        "machine": platform.machine(),
        "tls_leaf_sha256": hashlib.sha256(leaf).hexdigest(),
        "libcurl": runtime,
        "binary_sha256": digest(binary),
        "quiche_sha256": digest(library),
        "warmups": observations[:2],
        "row_fields": ["protocol", "handle_local_connection_id", "send_gap_ns", "completion_ns"],
        "paired_transfers": [observations[i:i+2] for i in range(2, len(observations), 2)],
        "minimum_send_gap_ns": min(row[2] for row in observations[1:]),
    }


if __name__ == "__main__":
    binary = BINARY.resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-h23-paired-") as directory:
        print(json.dumps(run(binary, library, Path(directory)), indent=2))
