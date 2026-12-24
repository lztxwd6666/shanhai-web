#!/usr/bin/env python3
"""Run default Client HTTP/2 multiplexing, streaming-upload, and proxy-auth
interop tests against independent Node.js HTTP/2 and proxy fixtures.

The script generates a temporary CA/server certificate, starts the Node
fixtures on owned loopback ports, and runs the client package test suite with
the fixture environment variables set. It never contacts an external network
or leaves processes behind.
"""

from __future__ import annotations

import json
import os
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]


def run_checked(args: list[str], *, cwd: Path, capture: bool = True) -> bytes:
    result = subprocess.run(args, cwd=cwd, capture_output=capture, check=False)
    if result.returncode:
        if capture:
            sys.stderr.write(result.stderr.decode("utf-8", errors="replace"))
        raise SystemExit(f"command failed ({result.returncode}): {' '.join(args)}")
    return result.stdout if capture else b""


def make_fixtures(work: Path, *, alt_localhost=False) -> None:
    run_checked(
        [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", "ca.key", "-out", "ca.pem", "-days", "2",
            "-subj", "/CN=Shanhai client loopback CA",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign",
        ],
        cwd=work,
    )
    run_checked(
        [
            "openssl", "req", "-newkey", "rsa:2048", "-nodes",
            "-keyout", "server.key", "-out", "server.csr",
            "-subj", "/CN=localhost",
        ],
        cwd=work,
    )
    (work / "server.ext").write_text(
        ("subjectAltName=DNS:localhost,DNS:alt.localhost,DNS:books.catalog.localhost,DNS:staff.catalog.localhost\n" if alt_localhost
         else "subjectAltName=DNS:localhost\n") +
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n",
        encoding="utf-8",
    )
    run_checked(
        [
            "openssl", "x509", "-req", "-in", "server.csr",
            "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
            "-days", "2", "-extfile", "server.ext", "-out", "server.pem",
        ],
        cwd=work,
    )


def wait_for_json(path: Path, process: subprocess.Popen[bytes], label: str) -> dict:
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise SystemExit(f"{label} exited before writing {path.name}")
        if path.exists() and path.stat().st_size > 0:
            try:
                return json.loads(path.read_text(encoding="utf-8"))
            except json.JSONDecodeError:
                pass
        time.sleep(0.05)
    raise SystemExit(f"{label} did not write {path.name} within 10 seconds")


def owned_ws_ca(work: Path, mode: str) -> Path:
    return work / f"ws-owned-{mode}.tls" / "ca.pem"


def start_owned_ws(work: Path, processes: list[subprocess.Popen[bytes]], mode: str):
    ready = work / f"ws-owned-{mode}.json"
    if mode in ("auth-wss", "abort-wss"):
        certs = owned_ws_ca(work, mode).parent
        certs.mkdir()
        make_fixtures(certs)
    peer = subprocess.Popen(
        [sys.executable, "-B", str(ROOT / "scripts/load/ws_owned_ping_peer.py"), str(ready), mode],
        cwd=ROOT,
    )
    processes.append(peer)
    port = wait_for_json(ready, peer, f"owned WS {mode}")["port"]
    return peer, str(port)


def verify_owned_ws(mode: str) -> int:
    key, test_filter = {
        "ping": ("SHANHAI_WS_OWNED_PING_PORT", "live owned WS Ping*"),
        "abort": ("SHANHAI_WS_OWNED_ABORT_PORT", "live owned WS local abort*"),
        "abort-wss": ("SHANHAI_WS_OWNED_ABORT_TLS_PORT", "live owned WSS local abort*"),
        "abort-close": ("SHANHAI_WS_OWNED_ABORT_CLOSE_PORT", "live owned WS abort during application Close*"),
        "binary-close": ("SHANHAI_WS_OWNED_BINARY_PORT", "live owned WS binary*"),
        "auth-wss": ("SHANHAI_WS_OWNED_AUTH_TLS_PORT", "live owned authenticated WSS*"),
    }[mode]
    with tempfile.TemporaryDirectory(prefix="shanhai-owned-ws-") as temporary:
        processes = []
        try:
            work = Path(temporary)
            env = os.environ.copy()
            if mode in ("auth-wss", "abort-wss"):
                env[key.removesuffix("_PORT") + "_CA"] = str(owned_ws_ca(work, mode))
            peer, env[key] = start_owned_ws(work, processes, mode)
            result = subprocess.run(
                ["moon", "test", "ws", "--target", "native", "--frozen", "--deny-warn",
                 "--enable-coverage", "--filter", test_filter],
                cwd=ROOT, env=env,
                check=False,
            )
            if result.returncode:
                return result.returncode
            return peer.wait(timeout=6)
        finally:
            for process in processes:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=5)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--coverage", action="store_true",
        help="run instrumented tests and write coverage.txt/coverage-full.txt",
    )
    selected = parser.add_mutually_exclusive_group()
    selected.add_argument("--filter", help="run only matching native client tests")
    selected.add_argument(
        "--early-upload-only", action="store_true",
        help="run only the two live early HTTP/2 upload response tests",
    )
    selected.add_argument("--ws-owned-ping-only", action="store_true",
                          help="run only the instrumented owned WebSocket Ping test")
    selected.add_argument("--ws-owned-abort-only", action="store_true",
                          help="run owned WebSocket abort during receive and while awaiting a Close reply")
    selected.add_argument("--ws-owned-abort-tls-only", action="store_true",
                          help="run only the verified WSS local-abort test")
    selected.add_argument("--ws-owned-binary-only", action="store_true",
                          help="run only the instrumented owned WebSocket binary test")
    selected.add_argument("--ws-owned-auth-tls-only", action="store_true",
                          help="run only the instrumented authenticated WSS test")
    args = parser.parse_args()
    test_filter = "early upload:*" if args.early_upload_only else args.filter
    if args.coverage and (test_filter is not None or args.ws_owned_ping_only
                          or args.ws_owned_abort_only or args.ws_owned_abort_tls_only
                          or args.ws_owned_binary_only
                          or args.ws_owned_auth_tls_only):
        parser.error("filtered fixture runs cannot generate a complete coverage report")
    if shutil.which("moon") is None:
        print("client_default_loopback: moon is required", file=sys.stderr)
        return 2
    if args.ws_owned_ping_only:
        return verify_owned_ws("ping")
    if args.ws_owned_abort_only:
        return verify_owned_ws("abort") or verify_owned_ws("abort-close")
    if args.ws_owned_abort_tls_only:
        return verify_owned_ws("abort-wss")
    if args.ws_owned_binary_only:
        return verify_owned_ws("binary-close")
    if args.ws_owned_auth_tls_only:
        return verify_owned_ws("auth-wss")
    if shutil.which("node") is None:
        print("client_default_loopback: node is required", file=sys.stderr)
        return 2
    node_version = subprocess.check_output(["node", "--version"], text=True).strip()
    print(f"fixture runtime: Node.js {node_version}")
    with tempfile.TemporaryDirectory(prefix="shanhai-client-loopback-") as directory:
        work = Path(directory)
        make_fixtures(work)
        processes: list[subprocess.Popen[bytes]] = []
        try:
            def start_mux(name: str, window: int = 4096, control_file: Path | None = None, concurrent_streams: int = 2) -> int:
                port_file = work / f"{name}.port"
                process = subprocess.Popen(
                    [
                        "node", str(ROOT / "scripts/load/h2_mux_loopback.cjs"),
                        str(work / "server.key"), str(work / "server.pem"),
                        str(port_file), str(window),
                        *([str(control_file)] if control_file else []),
                    ],
                    env={**os.environ, "SHANHAI_FIXTURE_MAX_STREAMS": str(concurrent_streams)},
                    cwd=work, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                )
                processes.append(process)
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    if process.poll() is not None:
                        raise SystemExit(
                            f"{name} fixture exited: "
                            + process.stderr.read().decode(errors="replace")
                        )
                    if port_file.exists() and port_file.stat().st_size > 0:
                        return int(port_file.read_text(encoding="utf-8").strip())
                    time.sleep(0.05)
                raise SystemExit(f"{name} fixture did not publish its port")

            mux_port = start_mux("mux")
            unknown_upload_port = start_mux("mux-unknown-upload", window=12)
            head_port = start_mux("mux-head")
            upload_one_slot_port = start_mux("mux-upload-one-slot", concurrent_streams=1)
            early_port = start_mux("mux-early")
            solo_port = start_mux("mux-early-solo")
            zero_port = start_mux("mux-zero-window", 0)
            def start_mux_with_control(name: str) -> tuple[int, int]:
                control_file = work / f"{name}-control.port"
                port = start_mux(name, control_file=control_file)
                deadline = time.monotonic() + 10
                while not control_file.exists() or not control_file.stat().st_size:
                    if time.monotonic() >= deadline:
                        raise SystemExit(f"{name} startup control did not publish its port")
                    time.sleep(0.05)
                return port, int(control_file.read_text(encoding="utf-8"))

            startup_port, startup_control_port = start_mux_with_control("mux-startup")
            warm_startup_port, warm_startup_control = start_mux_with_control("mux-warm-startup")

            def start_h1(name: str, alpn_mode: str = "explicit") -> str:
                config = work / f"{name}.json"
                peer = subprocess.Popen(
                    ["node", str(ROOT / "scripts/load/https_h1_loopback.cjs"),
                     str(work / "server.key"), str(work / "server.pem"), str(config), alpn_mode],
                    cwd=work, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                )
                processes.append(peer)
                return wait_for_json(config, peer, name)["origin"]

            # These tests assert listener-wide counters. Other tests must not
            # contribute requests or handshakes to their dedicated peers.
            counter_mux_port = start_mux("mux-counters")
            counter_h1_origin = start_h1("https-h1-counters")
            h1_origin = start_h1("https-h1")
            chunked_origin = start_h1("https-h1-chunked")
            conditional_head_origin = start_h1("https-h1-conditional-head")
            no_alpn_origin = start_h1("https-h1-no-alpn", "no-alpn")
            proxy_config = work / "proxy.json"
            proxy = subprocess.Popen(
                [
                    "node", str(ROOT / "scripts/load/proxy_auth_loopback.cjs"),
                    str(work / "server.key"), str(work / "server.pem"),
                    str(proxy_config), "ada", "s3:cret",
                ],
                cwd=work, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
            )
            processes.append(proxy)
            proxy_cfg = wait_for_json(proxy_config, proxy, "proxy auth fixture")
            env = {
                k: v for k, v in os.environ.items()
                if not k.startswith(("SHANHAI_H2_MUX_", "SHANHAI_PROXY_AUTH_", "SHANHAI_HTTPS_H1_"))
            }
            env.update(
                SHANHAI_H2_MUX_COUNTERS_URL=f"https://localhost:{counter_mux_port}",
                SHANHAI_HTTPS_H1_COUNTERS_URL=counter_h1_origin,
                SHANHAI_HTTPS_H1_URL=h1_origin,
                SHANHAI_HTTPS_H1_CHUNKED_URL=chunked_origin,
                SHANHAI_HTTPS_H1_CONDITIONAL_HEAD_URL=conditional_head_origin,
                SHANHAI_HTTPS_H1_NO_ALPN_URL=no_alpn_origin,
                SHANHAI_H2_MUX_STARTUP_URL=f"https://localhost:{startup_port}",
                SHANHAI_H2_MUX_STARTUP_CONTROL=f"http://127.0.0.1:{startup_control_port}",
                SHANHAI_H2_MUX_WARM_STARTUP_URL=f"https://localhost:{warm_startup_port}",
                SHANHAI_H2_MUX_WARM_STARTUP_CONTROL=f"http://127.0.0.1:{warm_startup_control}",
                SHANHAI_H2_MUX_UNKNOWN_UPLOAD_URL=f"https://localhost:{unknown_upload_port}",
                SHANHAI_H2_MUX_URL=f"https://localhost:{mux_port}",
                SHANHAI_H2_MUX_UPLOAD_ONE_SLOT_URL=f"https://localhost:{upload_one_slot_port}",
                SHANHAI_H2_MUX_HEAD_URL=f"https://localhost:{head_port}",
                SHANHAI_H2_MUX_EARLY_URL=f"https://localhost:{early_port}",
                SHANHAI_H2_MUX_SOLO_URL=f"https://localhost:{solo_port}",
                SHANHAI_H2_MUX_CA=str(work / "ca.pem"),
                SHANHAI_H2_MUX_ZERO_URL=f"https://localhost:{zero_port}",
                SHANHAI_PROXY_AUTH_HTTP=proxy_cfg["httpOrigin"],
                SHANHAI_PROXY_AUTH_HTTPS=proxy_cfg["httpsOrigin"],
                SHANHAI_PROXY_AUTH_H2=proxy_cfg["h2Origin"],
                SHANHAI_PROXY_AUTH_PROXY=proxy_cfg["proxy"],
                SHANHAI_PROXY_AUTH_CA=str(work / "ca.pem"),
            )
            if not args.coverage:
                command = ["moon", "test", "--target", "native", "-p", "client"]
                if test_filter is not None:
                    command += ["--frozen", "--deny-warn", "--filter", test_filter]
                result = subprocess.run(command, cwd=ROOT, env=env, check=False)
                return result.returncode
            def run_coverage(args: list[str], *, capture: bool = False):
                return subprocess.run(
                    args, cwd=ROOT, env=env, check=False,
                    capture_output=capture, text=capture,
                )
            if run_coverage(["moon", "coverage", "clean"]).returncode:
                return 1
            ws_peer, env["SHANHAI_WS_OWNED_PING_PORT"] = start_owned_ws(work, processes, "ping")
            abort_peer, env["SHANHAI_WS_OWNED_ABORT_PORT"] = start_owned_ws(work, processes, "abort")
            abort_close_peer, env["SHANHAI_WS_OWNED_ABORT_CLOSE_PORT"] = start_owned_ws(work, processes, "abort-close")
            binary_peer, env["SHANHAI_WS_OWNED_BINARY_PORT"] = start_owned_ws(work, processes, "binary-close")
            auth_peer, env["SHANHAI_WS_OWNED_AUTH_TLS_PORT"] = start_owned_ws(work, processes, "auth-wss")
            abort_tls_peer, env["SHANHAI_WS_OWNED_ABORT_TLS_PORT"] = start_owned_ws(work, processes, "abort-wss")
            env["SHANHAI_WS_OWNED_AUTH_TLS_CA"] = str(owned_ws_ca(work, "auth-wss"))
            env["SHANHAI_WS_OWNED_ABORT_TLS_CA"] = str(owned_ws_ca(work, "abort-wss"))
            if run_coverage([
                "moon", "test", "--target", "native", "--enable-coverage",
            ]).returncode:
                return 1
            if ws_peer.wait(timeout=6) != 0:
                raise SystemExit("owned WS Ping peer did not verify normal close")
            if abort_peer.wait(timeout=6) != 0:
                raise SystemExit("owned WS abort peer did not verify transport EOF")
            if abort_close_peer.wait(timeout=6) != 0:
                raise SystemExit("owned WS abort peer did not witness the client Close before disconnect")
            if abort_tls_peer.wait(timeout=6) != 0:
                raise SystemExit("owned WSS abort peer did not verify disconnect without WebSocket Close")
            if binary_peer.wait(timeout=6) != 0:
                raise SystemExit("owned WS binary peer did not verify normal close")
            if auth_peer.wait(timeout=6) != 0:
                raise SystemExit("owned authenticated WSS peer did not verify normal close")
            # `moon coverage analyze` runs the whole test suite again. Reading
            # the report from the trace the single `--enable-coverage` run
            # produced avoids executing stateful loopback fixtures twice and
            # silently discarding a failure in the second pass.
            summary = run_coverage(
                ["moon", "coverage", "report", "-f", "summary"],
                capture=True,
            )
            if summary.returncode:
                sys.stderr.write(summary.stderr)
                return summary.returncode
            (ROOT / "coverage.txt").write_text(summary.stdout, encoding="utf-8")
            full = run_coverage(
                ["moon", "coverage", "report", "-f", "full_summary"],
                capture=True,
            )
            if full.returncode:
                sys.stderr.write(full.stderr)
                return full.returncode
            (ROOT / "coverage-full.txt").write_text(full.stdout, encoding="utf-8")
            for line in summary.stdout.splitlines():
                if line.startswith("client "):
                    print("coverage:", line)
            return 0
        finally:
            for process in reversed(processes):
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
