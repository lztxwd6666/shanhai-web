"""Verify the native worker's parsed project settings over an owned HTTP connection."""

import json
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


def check(scratch):
    project = scratch / "service"
    subprocess.run([*CLI, "new", str(project), "--starter", "minimal"], check=True,
                   capture_output=True, timeout=10)
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    profile = project / "shanhai.dev.json"
    profile.write_text(json.dumps({
        "port": port, "max_connections": 9, "head_timeout_ms": 9001,
        "body_timeout_ms": 9002, "idle_timeout_ms": 9003,
    }), encoding="utf-8")
    entry = project / "main.mbt"
    body = entry.read_text(encoding="utf-8")
    anchor = "    @server.run_with(app, config~)"
    assert body.count(anchor) == 1
    entry.write_text(body.replace(anchor, r'''    let checked = app.try_get("/settings", _ => {
      @web.Response::text(
        "\{config.host}:\{config.port}/\{config.max_connections}/\{config.head_timeout_ms}/\{config.body_timeout_ms}/\{config.idle_timeout_ms}/\{config.shutdown_timeout_ms}",
      )
    })
    @server.run_with(checked, config~)'''), encoding="utf-8")
    log = scratch / "dev-profile.log"
    with log.open("wb") as output:
        process = subprocess.Popen(
            [*CLI, "dev", str(project), "--starter", "minimal"], cwd=scratch,
            stdin=subprocess.DEVNULL, stdout=output, stderr=output,
            env=dict(os.environ, TMPDIR=str(scratch), SHANHAI_MAX_CONNECTIONS="12"),
        )
        try:
            worker = wait_log(process, log, started, 55)
            status, _, _, data = owned_request(process, worker, port, "GET", "/settings")
            expected = f"127.0.0.1:{port}/9/9001/9002/9003/1500".encode("ascii")
            assert (status, data) == (200, expected), (status, data)
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
            status = process.wait(timeout=10)
    assert status == 0, log.read_text(encoding="utf-8")[-2000:]
    assert not Path(f"/proc/{worker}").exists()
    assert not list(scratch.glob("shanhai-dev-*"))
    print("PASS: project dev settings reached the generated native HTTP worker")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-profile-") as directory:
        check(Path(directory))
