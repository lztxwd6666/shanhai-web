"""Verify generated minimal/Tasks foreground reloads against owned HTTP workers."""

import argparse
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples/tasks"))
from verify_dev import CLI, owned_request, started, wait_log


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def file_snapshot(root):
    return {str(path.relative_to(root)): path.read_bytes()
            for path in root.rglob("*") if path.is_file()}


def check(profile, scratch):
    project = scratch / ("service-" + profile)
    subprocess.run([*CLI, "new", str(project), "--starter", profile], check=True,
                   capture_output=True, timeout=10)
    before = file_snapshot(project)
    if profile == "minimal":
        assert b"dev . --starter minimal --port 8080" in before["README.md"]
    port = available_port()
    log = scratch / (profile + ".log")
    flags = ["--starter", "minimal"] if profile == "minimal" else []
    with log.open("wb") as output:
        process = subprocess.Popen(
            [*CLI, "dev", str(project), "--port", str(port), *flags],
            cwd=scratch, stdin=subprocess.DEVNULL, stdout=output, stderr=output,
            env=dict(os.environ, TMPDIR=str(scratch)),
        )
        try:
            first = wait_log(process, log, started, 50)
            source = "main.mbt" if flags else "cmd/main/routes.mbt"
            route = "/" if flags else "/livez"
            original = b"hello from local/service-minimal" if flags else b"ok"
            update = b"reloaded owned service"
            status, _, _, body = owned_request(process, first, port, "GET", route)
            assert (status, body) == (200, original)
            changed = before[source].replace(b'"' + original + b'"', b'"' + update + b'"', 1)
            assert changed != before[source]
            (project / source).write_bytes(changed)
            second = wait_log(process, log, lambda content: started(content, first), 50)
            status, _, _, body = owned_request(process, second, port, "GET", route)
            assert (status, body) == (200, update)
            assert not Path(f"/proc/{first}").exists()
            assert file_snapshot(project) == {**before, source: changed}
            session, = scratch.glob("shanhai-dev-*")
            if flags:
                assert not list(session.glob("token"))
                assert not list(session.glob("*.sqlite3*"))
                assert "token file" not in log.read_text()
            else:
                assert (session / "token").is_file()
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
            assert process.wait(timeout=10) == 0
    assert not Path(f"/proc/{second}").exists()
    assert not list(scratch.glob("shanhai-dev-*"))
    with socket.socket() as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", port))
    print(f"verified generated {profile} dev reload, exact HTTP and owned cleanup")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--profile", choices=("minimal", "tasks"), default="minimal")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-starter-") as directory:
        check(args.profile, Path(directory))
