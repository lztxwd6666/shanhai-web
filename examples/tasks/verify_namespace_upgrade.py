"""Rehearse the 0.4.0 namespace edit on an actual pre-rename Tasks starter."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from verify_dev import ROOT, CLI, check_task, create_task, owned_get, owned_request, source_helper
from verify_packaged_launcher import provision_fixture_token, read_tasks, serving, task_row

OLD_MODULE = "shanhai/shanhai"
NEW_MODULE = "lztxwd6666/shanhai-web"
STARTER_PACKAGES = ("db", "http", "middleware", "server", "validation", "web", "testkit")


def build(project, target):
    subprocess.run(
        ["moon", "build", "cmd/main", "--target", "native", "--frozen", "--deny-warn",
         "--target-dir", str(target)],
        cwd=project, check=True, timeout=90,
    )
    binary, = (target / "native/debug/build").rglob("main.exe")
    return str(binary)


def rename_dependencies(project, old_checkout):
    app_manifest = project / "moon.mod"
    original = app_manifest.read_text(encoding="utf-8")
    imports = re.findall(r'^  "(shanhai/shanhai@[^"]+)",$', original, re.MULTILINE)
    assert len(imports) == 1
    checkout_manifest = (ROOT / "moon.mod").read_text(encoding="utf-8")
    version, = re.findall(r'^version = "([^"]+)"$', checkout_manifest, re.MULTILINE)
    app_manifest.write_text(original.replace(imports[0], NEW_MODULE + "@" + version, 1),
                            encoding="utf-8")

    package = project / "cmd/main/moon.pkg"
    text = package.read_text(encoding="utf-8")
    for name in STARTER_PACKAGES:
        before = '"' + OLD_MODULE + "/" + name + '"'
        assert text.count(before) == 1
        text = text.replace(before, '"' + NEW_MODULE + "/" + name + '"', 1)
    package.write_text(text, encoding="utf-8")

    workspace = project / "moon.work"
    text = workspace.read_text(encoding="utf-8")
    before = json.dumps(os.path.relpath(old_checkout, project), ensure_ascii=False)
    after = json.dumps(os.path.relpath(ROOT, project), ensure_ascii=False)
    assert text.count(before) == 1
    workspace.write_text(text.replace(before, after, 1), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("old_checkout", type=Path, help="source exported from pre-0.4 commit 501e669")
    old = parser.parse_args().old_checkout.resolve(strict=True)
    assert f'name = "{OLD_MODULE}"' in (old / "moon.mod").read_text(encoding="utf-8")

    with tempfile.TemporaryDirectory(prefix="shanhai-namespace-upgrade-") as directory:
        root = Path(directory)
        project = root / "owned-tasks"
        subprocess.run(
            [sys.executable, "-B", str(old / "scripts/shanhai.py"), "new", str(project)],
            cwd=root, check=True, capture_output=True, timeout=5,
        )
        helper = source_helper(project)
        helper.write_text('fn live_text() -> String { "local application edit" }\n', encoding="utf-8")
        sources = {path: path.read_bytes() for path in helper.parent.glob("*.mbt")}
        old_binary = build(project, root / "old-build")
        credentials = root / "credentials"
        credentials.mkdir(mode=0o700)
        token = provision_fixture_token(credentials)
        database = root / "retained.sqlite3"
        env = {"PATH": os.defpath, "SHANHAI_HOST": "127.0.0.1", "TASKS_TOKEN": token,
               "TASKS_DB": str(database), "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500"}
        old_log = root / "old.log"
        with serving([old_binary], root, env, old_log) as peer:
            owned_get(*peer, b"local application edit")
            location, created = create_task(*peer, token)
        before = database.read_bytes()
        assert read_tasks(database) == [task_row(created)]

        rename_dependencies(project, old)
        subprocess.run([*CLI, "tasks-check", str(project), "--dependency-plan"],
                       cwd=root, check=True, capture_output=True, timeout=5)
        new_binary = build(project, root / "new-build")
        assert database.read_bytes() == before
        assert all(path.read_bytes() == contents for path, contents in sources.items())

        new_log = root / "new.log"
        with serving([new_binary], root, env, new_log) as peer:
            owned_get(*peer, b"local application edit")
            check_task(*peer, token, location, created)
            status, _, _, body = owned_request(
                *peer, "PATCH", location, token=token, payload={"done": True},
            )
            assert (status, body) == (204, b"")
            updated = {**created, "done": True}
            check_task(*peer, token, location, updated)
        assert read_tasks(database) == [task_row(updated)]
        assert all(token.encode("ascii") not in log.read_bytes() for log in (old_log, new_log))
    print("Pre-0.4 Tasks project compiled under both namespaces; retained row and app edit verified")


if __name__ == "__main__":
    main()
