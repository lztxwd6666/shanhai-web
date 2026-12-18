"""Verify three ordinary HTTP responses from the owned Tasks dev loop on Linux."""

import http.client
import os
from pathlib import Path
import re
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.dont_write_bytecode = True
from dev_process import owns_socket

CLI = [sys.executable, "-B", str(ROOT / "scripts/shanhai.py")]
STARTED = re.compile(r"dev: listening on http://127\.0\.0\.1:(\d+) \(pid (\d+)\)")
ORIGINAL = '@web.Response::text("ok")'


def is_child(process, child):
    try:
        status = Path(f"/proc/{child}/status").read_text(encoding="ascii")
    except FileNotFoundError:
        return False
    return any(
        row.split() == ["PPid:", str(process.pid)] for row in status.splitlines()
    )


def wait_log(process, log, find, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        contents = log.read_text(encoding="utf-8", errors="replace")
        found = find(contents)
        if found is not None:
            return found
        if process.poll() is not None:
            raise RuntimeError(f"foreground dev exited with {process.returncode}: {contents[-2000:]}")
        time.sleep(0.05)
    raise RuntimeError(f"foreground dev did not reach its expected state: {contents[-2000:]}")


def started(text, previous=None):
    for _, pid in STARTED.findall(text):
        child = int(pid)
        if child != previous:
            return child
    return None


def owned_get(process, child, port, expected):
    if not is_child(process, child) or not owns_socket(child, port, "0A"):
        raise RuntimeError("refusing to connect without verified child listener ownership")
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        client.connect()
        peer_port = client.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            if owns_socket(child, port, "01", peer=peer_port):
                break
            time.sleep(0.025)
        else:
            raise RuntimeError("refusing to send a request to an unverified accepted socket")
        client.request("GET", "/livez", headers={"Connection": "close"})
        with client.getresponse() as response:
            got = (response.version, response.status, response.getheader("Content-Type"), response.read(20))
        if got != (11, 200, "text/plain; charset=utf-8", expected):
            raise RuntimeError(f"unexpected owned Tasks response: {got!r}")
    finally:
        client.close()


def run_edits(process, log, routes, port):
    old = wait_log(process, log, started, 55)
    owned_get(process, old, port, b"ok")
    original = routes.read_text(encoding="utf-8")
    if original.count(ORIGINAL) != 1:
        raise RuntimeError("the generated Tasks liveness route has changed")
    routes.write_text(original.replace(ORIGINAL, '@web.Response::text(42)'), encoding="utf-8")
    wait_log(
        process, log,
        lambda text: True if ("dev: build failed; keeping last good server:" in text
                              and "Expr Type Mismatch" in text) else None,
        50,
    )
    owned_get(process, old, port, b"ok")

    routes.write_text(original.replace(ORIGINAL, '@web.Response::text("reloaded")'), encoding="utf-8")
    new = wait_log(process, log, lambda text: started(text, old), 55)
    owned_get(process, new, port, b"reloaded")
    if is_child(process, old):
        raise RuntimeError("old server remained a child after replacement")
    return new


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-fixture-") as directory:
        root = Path(directory)
        temporary = root / "temporary"
        temporary.mkdir()
        project = root / "owned-tasks"
        log = root / "foreground.log"
        ignored_database = root / "unchanged.sqlite3"
        ignored_database.write_bytes(b"must not be opened or written")
        environment = dict(
            os.environ, TMPDIR=str(temporary), TASKS_DB=str(ignored_database),
            TASKS_TOKEN="unused-fixture", SHANHAI_PORT="0",
        )
        subprocess.run([*CLI, "new", str(project)], check=True, capture_output=True, timeout=5)
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserve:
            reserve.bind(("127.0.0.1", 0))
            port = reserve.getsockname()[1]
        with log.open("wb") as output:
            process = subprocess.Popen(
                [*CLI, "dev", str(project), "--port", str(port)],
                env=environment, stdout=output, stderr=output,
            )
            try:
                run_edits(process, log, project / "cmd/main/routes.mbt", port)
                token = next(temporary.glob("shanhai-dev-*/token"))
                if stat.S_IMODE(token.stat().st_mode) != 0o600 or token.stat().st_size != 65:
                    raise RuntimeError("development token is not a private temporary file")
            finally:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=8)
        if process.returncode or list(temporary.iterdir()):
            raise RuntimeError("foreground dev did not cleanly tear down owned resources")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as released:
            released.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            released.bind(("127.0.0.1", port))
        if list(project.glob("*.sqlite3*")) or ignored_database.read_bytes() != b"must not be opened or written":
            raise RuntimeError("foreground dev did not isolate its database")
        print("Owned IPv4 HTTP/1.1: original, last good after compile failure, valid edit, and teardown verified")


if __name__ == "__main__":
    main()
