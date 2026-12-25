"""Build a generated minimal service with middleware and verify owned HTTP reload."""

import http.client
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples/tasks"))
from verify_dev import CLI, is_child, started, wait_log
from dev_process import Control, await_listener, build_executable, owns_socket, stop_child


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def file_snapshot(project):
    return {str(path.relative_to(project)): path.read_bytes()
            for path in project.rglob("*") if path.is_file()}


def check_response(pid, port, greeting):
    assert owns_socket(pid, port, "0A"), "listener ownership not established"
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.connect()
        peer = conn.sock.getsockname()[1]
        deadline = time.monotonic() + 2
        while not owns_socket(pid, port, "01", peer=peer):
            if time.monotonic() >= deadline:
                raise RuntimeError("accepted socket is not owned by the verified worker")
            time.sleep(0.02)
        conn.request("GET", "/", headers={"Connection": "close"})
        with conn.getresponse() as response:
            assert (response.version, response.status, response.read(128)) == (11, 200, greeting)
            assert response.getheader("X-Content-Type-Options") == "nosniff"
            assert response.getheader("Strict-Transport-Security") is None
    finally:
        conn.close()


def edit_app(project):
    package = project / "moon.pkg"
    before = package.read_bytes()
    anchor = b'  "lztxwd6666/shanhai-web/server",\n'
    assert before.count(anchor) == 1
    package.write_bytes(before.replace(anchor, b'  "lztxwd6666/shanhai-web/middleware",\n' + anchor))
    entry = project / "main.mbt"
    before = entry.read_bytes()
    anchor = b"  @web.App::new()\n"
    layer = b"  .wrap(@middleware.security_headers(config=@middleware.SecurityHeaders::plaintext()))\n"
    assert before.count(anchor) == 1
    entry.write_bytes(before.replace(anchor, anchor + layer))
    (project / "middleware_wbtest.mbt").write_text('''///|
async test "minimal app applies plaintext middleware" {
  let response = @testkit.TestRequest::new(@http.Get, "/").send(minimal_app())
  assert_eq(response.header("X-Content-Type-Options"), Some("nosniff"))
  assert_eq(response.header("Strict-Transport-Security"), None)
}
''', encoding="utf-8")


def verify_direct(project, scratch, port, greeting):
    target = scratch / "build"
    report = subprocess.run(
        ["moon", "build", ".", "--target", "native", "--frozen", "--deny-warn",
         "--output-json", "--target-dir", str(target)],
        cwd=project, capture_output=True, check=True, timeout=60,
    ).stdout
    binary = build_executable(report, target, "local/service", package=".")
    env = {"SHANHAI_HOST": "127.0.0.1", "SHANHAI_PORT": str(port)}
    with subprocess.Popen([binary], cwd=project, env=env, start_new_session=True,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as worker:
        try:
            await_listener(worker, port, Control(), label="minimal middleware fixture")
            check_response(worker.pid, port, greeting)
        finally:
            stop_child(worker)
    print("verified direct generated native middleware and exact HTTP headers", flush=True)


def verify_foreground(project, scratch, greeting):
    before = file_snapshot(project)
    port = available_port()
    log = scratch / "dev.log"
    with log.open("wb") as output:
        process = subprocess.Popen([*CLI, "dev", project, "--port", str(port)], cwd=scratch,
                                   stdin=subprocess.DEVNULL, stdout=output, stderr=output,
                                   env=dict(os.environ, TMPDIR=str(scratch)))
        try:
            first = wait_log(process, log, started, 50)
            assert is_child(process, first)
            check_response(first, port, greeting)
            update = b"reloaded middleware service"
            changed = before["main.mbt"].replace(greeting, update, 1)
            assert changed != before["main.mbt"]
            (project / "main.mbt").write_bytes(changed)
            second = wait_log(process, log, lambda contents: started(contents, first), 50)
            assert is_child(process, second)
            check_response(second, port, update)
            assert not Path(f"/proc/{first}").exists()
            assert file_snapshot(project) == {**before, "main.mbt": changed}
            session, = scratch.glob("shanhai-dev-*")
            assert not (session / "token").exists() and not list(session.glob("*.sqlite3*"))
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
                assert process.wait(timeout=10) == 0
    assert not Path(f"/proc/{second}").exists()
    assert not list(scratch.glob("shanhai-dev-*"))
    with socket.socket() as reuse:
        reuse.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        reuse.bind(("127.0.0.1", port))
    print("verified minimal middleware dev startup, reload, unchanged inputs and cleanup")


def verify(scratch):
    project = scratch / "service"
    subprocess.run([*CLI, "new", "--starter", "minimal", project], check=True,
                   capture_output=True, timeout=10)
    edit_app(project)
    greeting = b"hello from local/service"
    test = subprocess.run(
        ["moon", "test", ".", "--target", "native", "--frozen", "--deny-warn",
         "--target-dir", str(scratch / "test")], cwd=project,
        capture_output=True, text=True, check=True, timeout=60,
    )
    assert "Total tests: 2, passed: 2, failed: 0." in test.stdout
    print("verified generated TestKit middleware and existing routes (2/2)", flush=True)
    verify_direct(project, scratch, available_port(), greeting)
    verify_foreground(project, scratch, greeting)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-minimal-middleware-") as directory:
        verify(Path(directory))
