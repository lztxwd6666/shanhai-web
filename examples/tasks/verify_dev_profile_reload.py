"""Check real same-port dev profile restarts, authenticated Tasks state, and invalid saves."""

import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import socket
import subprocess
import tempfile

from verify_dev import (
    CLI, check_stopped, check_task, create_task, is_child, owned_request, started,
    temporary_token, wait_log,
)


def fixture(project):
    subprocess.run([*CLI, "new", project, "--starter", "tasks"], check=True,
                   capture_output=True, timeout=10)
    routes = project / "cmd/main/routes.mbt"
    body = routes.read_text(encoding="utf-8")
    anchor = '  let api = app.group("/api", layers=[auth])'
    assert body.count(anchor) == 1
    # Only app-owned routes change; keep the supervisor's actual starter entrypoint.
    route = r'''  let api = api.try_get("/fixture-settings", _ => {
    let cfg = startup_settings().config
    @web.Response::text(
      "\{cfg.host}:\{cfg.port}/\{cfg.max_connections}/\{cfg.head_timeout_ms}/\{cfg.body_timeout_ms}/\{cfg.idle_timeout_ms}/\{cfg.shutdown_timeout_ms}",
    )
  })'''
    routes.write_text(body.replace(anchor, anchor + "\n" + route), encoding="utf-8")


def save(profile, port, limits):
    keys = ("max_connections", "head_timeout_ms", "body_timeout_ms", "idle_timeout_ms")
    data = {"port": port, **dict(zip(keys, limits, strict=True))}
    temporary = profile.with_suffix(".new")
    temporary.write_text(json.dumps(data), encoding="utf-8")
    temporary.replace(profile)


def readback(process, child, port, token, limits):
    status, _, _, body = owned_request(process, child, port, "GET", "/api/fixture-settings",
                                      token=token)
    expected = f"127.0.0.1:{port}/" + "/".join(str(value) for value in (*limits, 1500))
    assert (status, body) == (200, expected.encode("ascii")), (status, body)


def exercise(process, log, scratch, profile, port, first):
    child = wait_log(process, log, started, 55)
    token = temporary_token(log, scratch)
    readback(process, child, port, token, first)
    location, created = create_task(process, child, port, token)
    second = (7, 5101, 5102, 5103)
    save(profile, port, second)
    current = wait_log(process, log, lambda text: started(text, child), 8)
    assert not is_child(process, child)
    readback(process, current, port, token, second)
    check_task(process, current, port, token, location, created)

    save(profile, port, (0, *second[1:]))
    wait_log(process, log, lambda t: True if "shanhai.dev.json: max_connections" in t else None, 5)
    readback(process, current, port, token, second)
    check_task(process, current, port, token, location, created)
    other_port = 8080 if port != 8080 else 8081
    save(profile, other_port, second)
    wait_log(process, log, lambda t: True if "restart dev to change" in t else None, 5)
    readback(process, current, port, token, second)
    assert temporary_token(log, scratch) == token
    assert token.encode("ascii") not in log.read_bytes()


def counted_builds(root):
    real = shutil.which("moon")
    if real is None:
        raise RuntimeError("moon must be on PATH")
    tools = root / "tools"
    tools.mkdir()
    record = root / "build-count"
    wrapper = tools / "moon"
    wrapper.write_text("#!/bin/sh\n"
                       f'if [ "$1" = build ]; then echo build >> {shlex.quote(str(record))}; fi\n'
                       f'exec {shlex.quote(str(Path(real).absolute()))} "$@"\n',
                       encoding="utf-8")
    wrapper.chmod(0o700)
    return record, os.pathsep.join([str(tools), os.environ.get("PATH", os.defpath)])


def main(root):
    project = root / "owned-tasks"
    scratch = root / "supervisor"
    scratch.mkdir()
    fixture(project)
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    first = (3, 4101, 4102, 4103)
    profile = project / "shanhai.dev.json"
    save(profile, port, first)
    log = root / "foreground.log"
    record, path = counted_builds(root)
    with log.open("wb") as out:
        process = subprocess.Popen([*CLI, "dev", project], stdin=subprocess.DEVNULL,
                                   stdout=out, stderr=out, env=dict(os.environ, TMPDIR=str(scratch), PATH=path))
        try:
            exercise(process, log, scratch, profile, port, first)
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
            process.wait(timeout=10)
    check_stopped(process, scratch, port)
    assert record.read_text(encoding="ascii").splitlines() == ["build"]
    assert not list(project.glob("*.sqlite3*"))
    print("PASS: one native build, new worker, same loopback port and authenticated task; invalid limit/port retained worker")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-task-profile-") as root:
        main(Path(root))
