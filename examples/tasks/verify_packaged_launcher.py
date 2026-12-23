"""Verify a generated release artifact with synthetic credentials, without systemd."""

from contextlib import closing, contextmanager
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
from dev_process import owns_socket

LAUNCHER = ROOT / "docs/deploy/shanhai-tasks-start.sh"


@contextmanager
def serving(command, cwd, environment, log):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    environment = {**environment, "SHANHAI_PORT": str(port)}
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
        token = secrets.token_hex(32)
        credential = credentials / "tasks-token"
        fd = os.open(credential, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="ascii") as output:
            output.write(token + "\n")
        environment = {
            "PATH": os.defpath, "CREDENTIALS_DIRECTORY": str(credentials),
            "STATE_DIRECTORY": str(state), "SHANHAI_HOST": "127.0.0.1",
            "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500",
        }
        command = ["sh", str(LAUNCHER), str(artifact)]
        result = subprocess.run(
            [*command, "--check-config"], cwd=runtime, env=environment,
            capture_output=True, check=True, timeout=5,
        )
        assert result.stdout == b"tasks: environment configuration accepted\n"
        assert not result.stderr and not list(state.iterdir()) and not list(runtime.iterdir())
        first_log = root / "first.log"
        with serving(command, runtime, environment, first_log) as peer:
            location, created = create_task(*peer, token)
            check_task(*peer, token, location, created)
        database = state / "tasks.sqlite3"
        assert database.is_file() and not list(runtime.iterdir())
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
            assert conn.execute("SELECT id,title,done FROM tasks").fetchall() == [
                (int(created["id"]), created["title"], int(created["done"])),
            ]
        second_log = root / "second.log"
        with serving(command, runtime, environment, second_log) as peer:
            check_task(*peer, token, location, created)
        assert not list(runtime.iterdir())
        assert all(token.encode("ascii") not in log.read_bytes() for log in (first_log, second_log))
    print("Generated release launcher preflight, persistent state, and authenticated restart verified")


if __name__ == "__main__":
    main()
