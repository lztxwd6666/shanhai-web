#!/usr/bin/env python3
"""Verify sequential HTTP/2 Client exchanges against owned Node loopback."""
import argparse
import json
import os
from pathlib import Path
import select
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--coverage", action="store_true", help="instrument the native Client fixture")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory() as scratch:
        ports = Path(scratch)
        (ports / "empty").mkdir()
        ca = str(ports / "ca.pem")
        key = str(ports / "key.pem")
        subprocess.run(
            ["openssl", "req", "-new", "-newkey", "rsa:2048", "-x509", "-nodes",
             "-days", "1", "-subj", "/CN=fixture", "-addext", "subjectAltName=DNS:localhost",
             "-keyout", key, "-out", ca],
            check=True, timeout=15, capture_output=True,
        )
        with subprocess.Popen(
            ["node", root / "client/interop/h2_sequential_peer.mjs", key, ca],
            cwd=root, stdout=subprocess.PIPE, text=True,
        ) as peer:
            try:
                assert select.select([peer.stdout], [], [], 10)[0], "no listening ports"
                first, second = peer.stdout.readline().split()
                subprocess.run(
                    ["moon", "test", "client/http2_sequential_wbtest.mbt",
                     "--target", "native", "--deny-warn", "-j", "2",
                     *(["--enable-coverage"] if args.coverage else []),
                     *(["--verbose"] if os.getenv("SHANHAI_H2_SHORT") == "1" else [])],
                    cwd=root, check=True, timeout=120,
                    env={**os.environ, "SHANHAI_H2_REUSE_URL": f"https://localhost:{first}",
                         "SHANHAI_H2_REUSE_OTHER_URL": f"https://localhost:{second}",
                         "SHANHAI_H2_REUSE_CA": ca,
                         "SSL_CERT_FILE": ca, "SSL_CERT_DIR": str(ports / "empty")},
                )
            except subprocess.CalledProcessError:
                peer.terminate()
                records, _ = peer.communicate(timeout=5)
                print(records, flush=True)
                raise
            finally:
                peer.terminate()
                records, _ = peer.communicate(timeout=5)
    actual = [json.loads(line) for line in records.splitlines()]
    if os.getenv("SHANHAI_H2_SHORT") == "1":
        print("short-deadline peer observed:", actual)
        return
    expected = [
        ("origin", 1, 1, "/large", "GET"),
        ("origin", 1, 3, "/large", "GET"),
        ("origin", 1, 5, "/large", "HEAD"),
        ("origin", 2, 1, "/large", "HEAD"),
        ("other", 1, 1, "/large", "HEAD"),
        ("other", 2, 1, "/large", "HEAD"),
        ("origin", 1, 7, "/drain", "HEAD"),
        ("origin", 3, 1, "/large", "HEAD"),
        ("origin", 3, 3, "/wait", "GET"),
        ("origin", 4, 1, "/idle", "HEAD"),
        ("origin", 5, 1, "/large", "HEAD"),
        ("origin", 5, 3, "/complete", "HEAD"),
        ("origin", 6, 1, "/assign-cookie", "HEAD"),
        ("origin", 7, 1, "/with-cookie", "HEAD"),
    ]
    assert [(x["label"], x["session"], x["stream"], x["path"], x["verb"])
            for x in actual] == expected, actual
    print("verified: 2 large GETs then HEAD on streams 1/3/5, custom-root isolation, GOAWAY, idle closure, cancellation, clone close and cookie isolation")


if __name__ == "__main__":
    main()
