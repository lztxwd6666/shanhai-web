"""Build fresh Tasks and minimal starters and exercise their native listener profiles."""
import argparse
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from dev_process import Control, await_listener, build_executable, owns_socket, stop_child


def run(args, cwd, env=None, *, timeout=60):
    return subprocess.run(args, cwd=cwd, env=env, capture_output=True, timeout=timeout)


def check(result):
    if result.returncode:
        raise RuntimeError((result.stderr + result.stdout).decode(errors="replace")[:2048])
    return result.stdout


def get(program, args, project, env, port, path, expected):
    with subprocess.Popen([program, *args], cwd=project, env=env, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, start_new_session=True) as process:
        try:
            await_listener(process, port, Control(), label="generated starter")
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.connect()
                peer = conn.sock.getsockname()[1]
                deadline = time.monotonic() + 2
                while not owns_socket(process.pid, port, "01", peer=peer):
                    if time.monotonic() >= deadline or process.poll() is not None:
                        raise RuntimeError("accepted socket is not owned by the starter")
                    time.sleep(0.02)
                conn.request("GET", path, headers={"Connection": "close"})
                with conn.getresponse() as response:
                    if (response.status, response.read(128)) != (200, expected):
                        raise RuntimeError("wrong response from generated service")
            finally:
                conn.close()
        finally:
            stop_child(process)


def port():
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        return reserve.getsockname()[1]


def verify(root, kind, *, release=False):
    project = root / kind
    check(run([sys.executable, "-B", ROOT / "scripts/shanhai.py", "new", "--starter", kind,
               project], root))
    if kind == "minimal":
        readme = (project / "README.md").read_text(encoding="utf-8")
        assert "numeric IPv4 (127.0.0.1) or bracketed IPv6 ([::1])" in readme
    target = root / "build"
    package = "cmd/main" if kind == "tasks" else "."
    build = ["moon", "build", package, "--target", "native", "--frozen", "--deny-warn",
             "--output-json", "--target-dir", str(target)]
    if release:
        build.append("--release")
    report = check(run(build, project))
    binary = build_executable(report, target, f"local/{kind}", package=package)
    env = {"SHANHAI_HOST": "127.0.0.1"}
    db = project / "fixture.sqlite3"
    profile = project / "private-marker.json"
    args = ["--config", profile]
    chosen = port()
    profile.write_text(json.dumps({"port": chosen, "max_connections": 7}), encoding="utf-8")
    if kind == "tasks":
        env.update(TASKS_TOKEN=(project / ".local-token").read_text().strip(), TASKS_DB=str(db))
        check(run([binary, "--check-config", *args], project, env))
        if db.exists():
            raise RuntimeError("preflight created the database")
        path, expected = "/readyz", b"ready"
    else:
        path, expected = "/users/7", b'{"id":"7","greeting":"welcome"}'
        original = profile.read_bytes()
        with socket.socket() as occupied:
            occupied.bind(("127.0.0.1", 0))
            occupied.listen()
            occupied_port = occupied.getsockname()[1]
            # A config-only check is not a port-availability probe.
            profile.write_text(json.dumps({"port": occupied_port, "max_connections": 7}),
                               encoding="utf-8")
            selected = run([binary, "--check-config", *args], project, env, timeout=4)
            assert (selected.returncode, selected.stdout, selected.stderr) == (
                0, b"minimal: listener profile and environment configuration accepted\n", b"",
            ), selected.stderr
            effective = {**env, "SHANHAI_PORT": str(occupied_port)}
            default = run([binary, "--check-config"], project, effective, timeout=4)
            assert (default.returncode, default.stdout, default.stderr) == (
                0, b"minimal: environment configuration accepted\n", b"",
            ), default.stderr
            # The original owned occupant still holds the port.
            assert occupied.getsockname()[1] == occupied_port
        profile.write_bytes(original)
        bad_port = run([binary, "--check-config", *args], project,
                       {**env, "SHANHAI_PORT": "0"}, timeout=4)
        assert bad_port.returncode == 1 and b"SHANHAI_PORT" in bad_port.stderr, (bad_port.returncode, bad_port.stdout, bad_port.stderr)
        assert not bad_port.stdout
        # localhost is a natural developer setting, but the TCP listener
        # uses numeric addresses, not DNS. Explain the accepted syntax in
        # both preflight and normal startup rather than just saying "bad".
        hostname = {**env, "SHANHAI_HOST": "localhost", "SHANHAI_PORT": str(chosen)}
        for invocation in (["--check-config", *args], args):
            bad_host = run([binary, *invocation], project, hostname, timeout=4)
            assert bad_host.returncode == 1 and not bad_host.stdout, bad_host
            assert b"bad listen address" in bad_host.stderr, bad_host.stderr
            assert b"numeric IPv4" in bad_host.stderr and b"[::1]" in bad_host.stderr, bad_host.stderr
        ipv6 = run([binary, "--check-config", *args], project,
                   {**env, "SHANHAI_HOST": "[::1]"}, timeout=4)
        assert (ipv6.returncode, ipv6.stdout, ipv6.stderr) == (
            0, b"minimal: listener profile and environment configuration accepted\n", b"",
        ), ipv6.stderr
        print("PASS: localhost rejected with numeric IPv4/bracketed IPv6 guidance; IPv6 check-only accepted")
        assert not list(project.glob("*.sqlite3*"))
        print("PASS: generated minimal check-only profile/environment, occupied port, invalid settings")
    get(binary, args, project, env, chosen, path, expected)
    with socket.socket() as unavailable:
        unavailable.bind(("127.0.0.1", 0))
        chosen = port()
        profile.write_text(json.dumps({"port": unavailable.getsockname()[1]}).ljust(8192),
                           encoding="utf-8")
        env["SHANHAI_PORT"] = str(chosen)
        get(binary, args, project, env, chosen, path, expected)

    # Invalid explicit files fail even when an environment override would win.
    fresh_db = project / "must-not-create.sqlite3"
    if kind == "tasks":
        env["TASKS_DB"] = str(fresh_db)
    def reject(diagnostic):
        commands = (args, ["--check-config", *args]) if kind == "minimal" else (args,)
        for invocation in commands:
            rejected = run([binary, *invocation], project, env, timeout=4)
            output = rejected.stderr + rejected.stdout
            if rejected.returncode != 1 or diagnostic not in output or b"private-marker" in output:
                raise RuntimeError(f"{kind}: expected {diagnostic!r}, status {rejected.returncode}, "
                                   f"matched={diagnostic in output}, echoed={b'private-marker' in output}")

    for data, diagnostic in ((b'{"private-marker":true}', b"unknown listener profile field"),
                             (b"{}" + b" " * 8191, b"exceeds 8192 bytes"),
                             (b"\xff", b"not UTF-8")):
        profile.write_bytes(data)
        reject(diagnostic)
    profile.unlink()
    reject(b"cannot read listener profile")
    profile.mkdir()
    reject(b"must be a regular file")
    profile.rmdir()
    if fresh_db.exists():
        raise RuntimeError("invalid profile created the database")

    (project / "listener.json").write_bytes(b"not JSON")
    if kind == "minimal":
        implicit = run([binary, "--check-config"], project, env, timeout=4)
        assert (implicit.returncode, implicit.stdout, implicit.stderr) == (
            0, b"minimal: environment configuration accepted\n", b"",
        ), implicit.stderr
    get(binary, [], project, env, chosen, path, expected)  # no implicit discovery
    print(f"PASS: generated {kind}: file port, environment override, no discovery and safe rejection")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--starter", choices=("tasks", "minimal"),
                        help="verify only this starter (default: both)")
    parser.add_argument("--release", action="store_true", help="build release artifacts")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="shanhai-starter-config-") as directory:
        for starter in (args.starter,) if args.starter else ("tasks", "minimal"):
            verify(Path(directory), starter, release=args.release)
