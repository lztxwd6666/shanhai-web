#!/usr/bin/env python3
"""Learn HTTP/3 via Alt-Svc on an owned, verified HTTPS origin."""
import argparse
import os
from pathlib import Path
import select
import subprocess
import tempfile

from h3_restart_certificate import prepare
from h3_smoke import HOST, SERVER_NAME


def check_get(work, port, path, *, cache, protocol, expected_version, expected_body, expected_alt):
    headers, body = work / "headers", work / "response"
    run = subprocess.run([
        "curl", "-q", "--silent", "--show-error", *protocol, "--noproxy", "*",
        "--resolve", f"{SERVER_NAME}:{port}:{HOST}", "--cacert", str(work / "ca.pem"),
        "--max-time", "4", "--alt-svc", str(work / cache), "--dump-header", str(headers),
        "--output", str(body), "--write-out", "%{http_version} %{response_code}",
        f"https://{SERVER_NAME}:{port}{path}",
    ], capture_output=True, check=True, timeout=5)
    fields = [line.split(b":", 1)[1].strip() for line in headers.read_bytes().splitlines()
              if line.lower().startswith(b"alt-svc:")]
    observed = run.stdout, body.read_bytes(), fields
    expected = expected_version + b" 200", expected_body, expected_alt
    if observed != expected:
        raise ValueError(f"{path}: expected {expected!r}, got {observed!r}")
    print(f"{path}: HTTP/{run.stdout.decode()} Alt-Svc={fields!r}")
    return headers.read_bytes()


def check_hop_fields(work, port, expected_alt):
    observed = []
    for protocol, version in (("--http1.1", b"1.1"), ("--http2", b"2"), ("--http3-only", b"3")):
        raw = check_get(work, port, "/", cache="hop-" + version.decode(),
                        protocol=[protocol], expected_version=version,
                        expected_body=b"hello from the same origin",
                        expected_alt=[] if version == b"3" else expected_alt)
        fields = {}
        for line in raw.splitlines():
            if b":" in line:
                name, value = line.split(b":", 1)
                fields.setdefault(name.lower(), []).append(value.strip())
        assert fields.get(b"x-demo-receipt") == [b"visible"], (version, fields)
        assert fields.get(b"content-length") == [b"26"], (version, fields)
        assert len(fields.get(b"date", [])) == 1, (version, fields)
        hop = tuple(fields.get(name, []) for name in (b"x-demo-hop", b"x-other-hop"))
        print(f"HTTP/{version.decode()} hop fields: {hop!r}")
        observed.append(hop)
        if version != b"1.1":
            assert b"connection" not in fields, (version, fields)
    assert observed == [([b"local note"], [b"local preference"]), ([], []), ([], [])], observed


def verify(binary, work, library, *, hop_fields_only=False):
    prepare(work)
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST=HOST,
               SHANHAI_QUICHE_LIB=str(library), SHANHAI_H3_DISCOVERY_DEMO="1")
    with subprocess.Popen([binary], cwd=work, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) as server:
        try:
            if not select.select([server.stderr], [], [], 4)[0]:
                raise RuntimeError("combined listener did not become ready")
            key, _, actual = server.stderr.readline().strip().partition(b"=")
            if key != b"combined HTTPS/H3 ready port" or not actual.isdigit():
                raise ValueError("missing combined listener readiness")
            port = int(actual)
            if not 0 < port <= 65535:
                raise ValueError("invalid actual port")
            expected = [f'h3=":{port}"; ma=60'.encode()]
            if hop_fields_only:
                check_hop_fields(work, port, expected)
                return
            check_get(work, port, "/", cache="normal", protocol=["--http2"],
                      expected_version=b"2", expected_body=b"hello from the same origin",
                      expected_alt=expected)
            # Fresh process, persisted discovery cache, no explicit HTTP/3 option.
            check_get(work, port, "/", cache="normal", protocol=[], expected_version=b"3",
                      expected_body=b"hello from the same origin", expected_alt=[])
            for option, version in (("--http1.1", b"1.1"), ("--http2", b"2")):
                cache = "cached-" + version.decode()
                check_get(work, port, "/catalog", cache=cache, protocol=[option],
                          expected_version=version, expected_body=b"cached catalog", expected_alt=expected)
                check_get(work, port, "/catalog", cache=cache, protocol=[], expected_version=b"3",
                          expected_body=b"cached catalog", expected_alt=[])
                # A fresh cache forces the first hop through the TCP listener.
                check_get(work, port, "/catalog/local-policy", cache=cache + "-policy",
                          protocol=[option], expected_version=version, expected_body=b"local catalog",
                          expected_alt=[b"clear"])
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)
    print("verified same-origin Alt-Svc: HTTPS/1.1 and HTTPS/2 cache hits → HTTP/3; application clear preserved")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hop-fields-only", action="store_true",
                        help="verify nominated response hop fields and exact receipt over H1/H2/H3")
    args = parser.parse_args()
    binary = Path("_build/h3_example/native/release/build/examples/h3/h3.exe").resolve(strict=True)
    library = Path(os.environ["SHANHAI_QUICHE_LIB"]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-alt-svc-") as tmp:
        verify(binary, Path(tmp) / "fixture", library, hop_fields_only=args.hop_fields_only)
