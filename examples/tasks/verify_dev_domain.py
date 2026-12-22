"""Verify a generated Tasks domain-package edit over owned loopback."""

import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from verify_dev import (
    ROOT, check_stopped, check_task, create_task, development_command,
    owned_request, started, temporary_token, wait_log,
)


def domain_source(project):
    package = project / "cmd/main/moon.pkg"
    manifest = package.read_bytes()
    updated = manifest.replace(b'import {\n', b'import {\n  "local/owned-tasks/domain",\n', 1)
    package.write_bytes(updated)
    routes = project / "cmd/main/routes.mbt"
    text = routes.read_text()
    original = "let title = trim_task_title(input.title)"
    assert text.count(original) == 1
    routes.write_text(text.replace(original, "let title = @domain.normalize(trim_task_title(input.title))"))
    domain = project / "domain"
    domain.mkdir()
    (domain / "moon.pkg").write_text('supported_targets = "-all+native"\n')
    source = domain / "title.mbt"
    source.write_text('///|\n/// Normalize a task title.\npub fn normalize(title : String) -> String { title }\n')
    return source


def manifests(project):
    return {name: (project / name).read_bytes() for name in (
        "moon.mod", "moon.work", "cmd/main/moon.pkg", "domain/moon.pkg",
    )}


def verify(process, log, project, source, temporary, port):
    initial = manifests(project)
    old = wait_log(process, log, started, 55)
    token = temporary_token(log, temporary)
    location, created = create_task(process, old, port, token)
    source.write_text(
        '///|\n/// Add the review prefix to new tasks.\n'
        'pub fn normalize(title : String) -> String { "review: " + title }\n'
    )
    child = wait_log(process, log, lambda text: started(text, old), 55)
    assert child != old
    check_task(process, child, port, token, location, created)
    fields = {"title": "another task", "done": False}
    status, media, new_location, data = owned_request(
        process, child, port, "POST", "/api/tasks", token=token, payload=fields,
    )
    assert (status, media) == (201, "application/json")
    new = json.loads(data)
    assert new == {"id": new["id"], "title": "review: another task", "done": False}
    assert new_location == "/api/tasks/" + new["id"] and new_location != location
    check_task(process, child, port, token, new_location, new)
    assert temporary_token(log, temporary) == token
    assert manifests(project) == initial
    assert token.encode("ascii") not in log.read_bytes()


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-domain-") as directory:
        root = Path(directory)
        project = root / "owned-tasks"
        temporary = root / "temporary"
        temporary.mkdir()
        log = root / "foreground.log"
        command = development_command(project, ROOT)
        source = domain_source(project)
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserved:
            reserved.bind(("127.0.0.1", 0))
            port = reserved.getsockname()[1]
        command[-1] = str(port)
        command.append("--with-domain")
        env = dict(os.environ, TMPDIR=str(temporary))
        with log.open("wb") as output:
            process = subprocess.Popen(command, cwd=ROOT, env=env, stdout=output, stderr=output)
            try:
                verify(process, log, project, source, temporary, port)
            finally:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=8)
        check_stopped(process, temporary, port)
        subprocess.run(
            ["moon", "check", "cmd/main", "--target", "native", "--frozen", "--deny-warn"],
            cwd=project, check=True, capture_output=True, timeout=45,
        )
    print("domain-only save changed new task titles; original task, token and manifests preserved")


if __name__ == "__main__":
    main()
