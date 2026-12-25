"""Verify a generated release artifact with synthetic credentials, without systemd."""

from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace

sys.dont_write_bytecode = True
from verify_dev import ROOT, check_task, create_task, development_command, owned_request
from verify_strict_copy import snapshot
from dev_process import owns_socket

LAUNCHER = ROOT / "docs/deploy/shanhai-tasks-start.sh"


@contextmanager
def serving(command, cwd, environment, log, *, file_port=None):
    if file_port is None:
        with socket.socket() as reserve:
            reserve.bind(("127.0.0.1", 0))
            port = reserve.getsockname()[1]
        environment = {**environment, "SHANHAI_PORT": str(port)}
    else:
        port = file_port
    with log.open("wb") as output, subprocess.Popen(
        command, cwd=cwd, env=environment, stdout=output, stderr=output,
    ) as process:
        try:
            deadline = time.monotonic() + 6
            while not owns_socket(process.pid, port, "0A"):
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("packaged Tasks did not open its owned listener")
                time.sleep(0.025)
            peer = SimpleNamespace(pid=os.getpid()), process.pid, port
            status, _, _, body = owned_request(*peer, "GET", "/readyz")
            assert (status, body) == (200, b"ready")
            yield peer
            assert process.poll() is None
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=2)
        assert process.returncode in (0, -signal.SIGTERM, 128 + signal.SIGTERM), (
            f"unexpected packaged Tasks stop status: {process.returncode}"
        )


def provision_fixture_token(directory):
    token = secrets.token_hex(32)
    fd = os.open(directory / "tasks-token", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="ascii") as output:
        output.write(token + "\n")
    return token


def read_tasks(database):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
        return conn.execute("SELECT id,title,done FROM tasks ORDER BY id").fetchall()


def task_row(task):
    return int(task["id"]), task["title"], int(task["done"])


def verify_restore(root, command, runtime, environment, original, location, created):
    before = original.read_bytes()
    restored_state = root / "restored state"
    restored_credentials = root / "restored credentials"
    for folder in (restored_state, restored_credentials):
        folder.mkdir(mode=0o700)
    restored = restored_state / original.name
    snapshot(original, restored)
    assert read_tasks(restored) == [task_row(created)]
    token = provision_fixture_token(restored_credentials)
    restored_env = {**environment, "STATE_DIRECTORY": str(restored_state),
                    "CREDENTIALS_DIRECTORY": str(restored_credentials)}
    log = root / "restore.log"
    with serving(command, runtime, restored_env, log) as peer:
        check_task(*peer, token, location, created)
        new_location, new_task = create_task(*peer, token)
        assert int(new_task["id"]) > int(created["id"])
        check_task(*peer, token, new_location, new_task)
    assert read_tasks(restored) == [task_row(created), task_row(new_task)]
    assert read_tasks(original) == [task_row(created)] and original.read_bytes() == before
    assert token.encode("ascii") not in log.read_bytes()


def preflight_profile(root, command, runtime, environment, state):
    profile = root / "listener's settings.json"
    profiled = [*command, "--config", str(profile)]
    preflight = [*command, "--check-config", "--config", str(profile)]
    with socket.socket() as occupied:
        occupied.bind(("127.0.0.1", 0))
        occupied.listen()
        port = occupied.getsockname()[1]
        profile.write_text(json.dumps({"port": port, "max_connections": 8}), encoding="utf-8")
        original = profile.read_bytes()
        result = subprocess.run(
            preflight, cwd=runtime, env=environment, capture_output=True, timeout=5,
        )
        assert (result.returncode, result.stdout, result.stderr) == (
            0, b"tasks: listener profile and environment configuration accepted\n", b"",
        ), result.stderr
    assert not list(state.iterdir()) and not list(runtime.iterdir())
    profile.write_bytes(b'{"private-marker":true}')
    override = {**environment, "SHANHAI_PORT": str(port)}
    for invalid in (preflight, profiled):
        rejected = subprocess.run(
            invalid, cwd=runtime, env=override, capture_output=True, timeout=5,
        )
        assert rejected.returncode == 1 and not rejected.stdout and b"unknown listener profile field" in rejected.stderr
        assert b"private-marker" not in rejected.stderr
    assert not list(state.iterdir()) and not list(runtime.iterdir())
    profile.write_bytes(original)
    return profiled, port, profile, original


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-packaged-launcher-") as directory:
        root = Path(directory)
        project = root / "owned-tasks"
        development_command(project, ROOT)
        target = root / "build"
        subprocess.run(
            ["moon", "build", "cmd/main", "--target", "native", "--release",
             "--frozen", "--deny-warn", "--target-dir", str(target)],
            cwd=project, check=True, timeout=120,
        )
        artifact, = (target / "native/release/build").rglob("main.exe")
        credentials = root / "fixture credentials"
        state = root / "fixture state"
        runtime = root / "separate runtime"
        for folder in (credentials, state, runtime):
            folder.mkdir(mode=0o700)
        token = provision_fixture_token(credentials)
        environment = {
            "PATH": os.defpath, "CREDENTIALS_DIRECTORY": str(credentials),
            "STATE_DIRECTORY": str(state), "SHANHAI_HOST": "127.0.0.1",
            "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500",
        }
        command = ["sh", str(LAUNCHER), str(artifact)]
        # Syntax and limits, not port availability: even an occupied address
        # passes preflight and must leave both state and runtime untouched.
        with socket.socket() as occupied:
            occupied.bind(("127.0.0.1", 0))
            occupied.listen()
            preflight_env = {**environment, "SHANHAI_PORT": str(occupied.getsockname()[1])}
            result = subprocess.run(
                [*command, "--check-config"], cwd=runtime, env=preflight_env,
                capture_output=True, check=True, timeout=5,
            )
        assert result.stdout == b"tasks: environment configuration accepted\n"
        assert not result.stderr and not list(state.iterdir()) and not list(runtime.iterdir())
        profiled, file_port, profile, original = preflight_profile(
            root, command, runtime, environment, state,
        )
        first_log = root / "first.log"
        with serving(profiled, runtime, environment, first_log, file_port=file_port) as peer:
            location, created = create_task(*peer, token)
            check_task(*peer, token, location, created)
        database = state / "tasks.sqlite3"
        assert database.is_file() and not list(runtime.iterdir())
        assert read_tasks(database) == [task_row(created)]
        second_log = root / "second.log"
        with socket.socket() as occupied:
            occupied.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            occupied.bind(("127.0.0.1", file_port))
            occupied.listen()
            # Keep the profile port unavailable; the deployment environment
            # must override it for the same profiled startup and state.
            with serving(profiled, runtime, environment, second_log) as peer:
                check_task(*peer, token, location, created)
        assert profile.read_bytes() == original
        verify_restore(root, command, runtime, environment, database, location, created)
        assert not list(runtime.iterdir())
        assert all(token.encode("ascii") not in log.read_bytes() for log in (first_log, second_log))
    print("Generated release launcher profile preflight, file port, environment override, persistent state, authenticated restart, and separate SQLite restore verified")


if __name__ == "__main__":
    main()
