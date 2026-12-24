"""Build fresh Tasks and minimal starters and exercise their native listener profiles."""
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


def verify(root, kind):
    project = root / kind
    check(run([sys.executable, "-B", ROOT / "scripts/shanhai.py", "new", "--starter", kind,
               project], root))
    target = root / "build"
    package = "cmd/main" if kind == "tasks" else "."
    report = check(run(["moon", "build", package, "--target", "native", "--frozen", "--deny-warn",
                        "--output-json", "--target-dir", str(target)], project))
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
        rejected = run([binary, *args], project, env, timeout=4)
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
    get(binary, [], project, env, chosen, path, expected)  # no implicit discovery
    print(f"PASS: generated {kind}: file port, environment override, no discovery and safe rejection")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-starter-config-") as directory:
        for starter in ("tasks", "minimal"):
            verify(Path(directory), starter)
