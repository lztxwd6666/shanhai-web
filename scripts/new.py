#!/usr/bin/env python3
"""Create a native MoonBit backend next to a full Shanhai source checkout, without a registry."""
import argparse
import json
import os
import re
import secrets
import shlex
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "examples" / "tasks"
APP_FILES = ("moon.pkg", "main.mbt", "routes.mbt", "store.mbt", "tasks_wbtest.mbt")


def tasks_workspace_members(project: Path) -> list[str]:
    """The paired checkout layout written by the Tasks starter generator."""
    return [".", os.path.relpath(ROOT, project)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new directory, e.g. ../my-api")
    args = parser.parse_args()
    target = args.destination.parent.resolve() / args.destination.name
    if not re.fullmatch(r"[a-z][a-z0-9_-]*", target.name):
        parser.error("use a lowercase project name, e.g. my-api")
    if ROOT == target or ROOT in target.parents:
        parser.error("choose a directory outside the checkout, e.g. ../my-api")
    if not target.parent.is_dir():
        parser.error(f"parent does not exist: {target.parent}")

    # moon.work resolves the import locally; the version tracks the checkout.
    manifest = (ROOT / "moon.mod").read_text(encoding="utf-8")
    version = re.search(r'^version\s*=\s*"([^"]+)"', manifest, re.M)
    if not version:
        parser.error("could not read the Shanhai version from moon.mod")
    members = json.dumps(tasks_workspace_members(target), ensure_ascii=False)
    if target.exists() or target.is_symlink():
        parser.error(f"refusing to overwrite {target}")
    for name in (*APP_FILES, "README.md"):
        if not (EXAMPLE / name).is_file():
            parser.error(
                f"missing examples/tasks/{name}; run from a full Shanhai source checkout"
            )
    try:
        target.mkdir(mode=0o700)
    except FileExistsError:
        parser.error(f"refusing to overwrite {target}")

    app = target / "cmd" / "main"
    app.mkdir(parents=True)
    for name in APP_FILES:
        shutil.copyfile(EXAMPLE / name, app / name)
    shutil.copyfile(EXAMPLE / "README.md", target / "README.md")
    (target / "moon.work").write_text(f"members = {members}\n", encoding="utf-8")
    (target / "moon.mod").write_text(
        f'name = "local/{target.name}"\n\nversion = "0.1.0"\n\n'
        f'import {{\n  "shanhai/shanhai@{version[1]}",\n}}\n\n'
        'preferred_target = "native"\n\nsupported_targets = "-all+native"\n',
        encoding="utf-8",
    )
    for ignore in (".gitignore", ".moonignore", ".dockerignore"):
        (target / ignore).write_text(
            "_build/\n.mooncakes/\n.local-token\n*.sqlite3\n*.sqlite3-*\n",
            encoding="utf-8",
        )
    fd = os.open(target / ".local-token", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as token:
        token.write(secrets.token_hex(32) + "\n")
    print(f"cd {shlex.quote(str(target))}")
    print("moon test cmd/main --target native")
    run = 'TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native'
    print(run + " -- --check-config")
    print(run)


if __name__ == "__main__":
    main()
