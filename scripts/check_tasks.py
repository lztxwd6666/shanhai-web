#!/usr/bin/env python3
"""Check the local layout of a generated Tasks project without running Moon."""
from __future__ import annotations

import argparse
import json
import os
import stat
import sys
from pathlib import Path

# The check must not create a cache even when invoked without Python -B.
sys.dont_write_bytecode = True

from dev_inputs import DIRECTORY_FLAGS, ScanError, load_baseline, rebuild_plan, snapshot
from new import tasks_workspace_members

WORKSPACE_LIMIT = 16 * 1024
TASKS_PACKAGE = "cmd/main"
REQUIRED_INPUTS = {"moon.work", f"{TASKS_PACKAGE}/moon.pkg", f"{TASKS_PACKAGE}/main.mbt"}


def read_members(project: Path) -> list[str]:
    """Read only the fixed, bounded workspace file, not its member paths."""
    try:
        directory = os.open(project, DIRECTORY_FLAGS)
        try:
            info = os.stat("moon.work", dir_fd=directory, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode):
                raise ScanError("moon.work must be a regular file")
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            with os.fdopen(os.open("moon.work", flags, dir_fd=directory), "rb") as source:
                if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                    raise ScanError("moon.work must be a regular file")
                data = source.read(WORKSPACE_LIMIT + 1)
        finally:
            os.close(directory)
    except OSError as error:
        raise ScanError(f"could not read moon.work: {error}") from error
    if len(data) > WORKSPACE_LIMIT:
        raise ScanError("moon.work exceeds the 16 KiB starter workspace limit")
    try:
        key, _, value = data.decode("utf-8").partition("=")
        members = json.loads(value)
    except (ValueError, RecursionError) as error:
        raise ScanError("expected the generated two-member moon.work") from error
    if (
        key.strip() != "members"
        or not isinstance(members, list)
        or len(members) != 2
        or members[0] != "."
        or not isinstance(members[1], str)
    ):
        raise ScanError("expected the generated two-member moon.work")
    return members


def check_project(
    project: Path, baseline_path: Path | None, *, include_commands: bool = False,
) -> dict[str, object]:
    current = snapshot(project)
    missing = sorted(REQUIRED_INPUTS - {entry.path for entry in current})
    if missing:
        raise ScanError("missing generated inputs: " + ", ".join(missing))
    # Resolve the CLI path's parent the same way the generator does. Do not
    # resolve or open any path supplied by the workspace file itself.
    project = project.parent.resolve() / project.name
    expected = tasks_workspace_members(project)
    if read_members(project) != expected:
        member = json.dumps(expected[1], ensure_ascii=False)
        raise ScanError(
            "moon.work does not point to this Shanhai checkout; "
            f"expected second member {member}"
        )
    plan = (
        None if baseline_path is None
        else rebuild_plan(load_baseline(baseline_path), current)
    )
    result: dict[str, object] = {
        "workspace_matches_checkout": True,
        "tracked_inputs": len(current),
        "plan": plan,
    }
    if include_commands:
        common = [TASKS_PACKAGE, "--target", "native", "--frozen", "--deny-warn"]
        result["command_plan"] = {
            "cwd": str(project),
            "commands": {
                "check": ["moon", "check", *common, "--no-mbti"],
                "test": ["moon", "test", *common],
            },
        }
    return result


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("project", type=Path, help="generated Tasks module directory")
    parser.add_argument(
        "--plan-against", type=Path, metavar="SNAPSHOT",
        help="include a tracked-input comparison against a saved dev_inputs snapshot",
    )
    parser.add_argument(
        "--command-plan", action="store_true",
        help="include fixed command arguments for a frozen native check and test; never runs them",
    )


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    try:
        result = check_project(args.project, args.plan_against, include_commands=args.command_plan)
    except (OSError, ScanError) as error:
        parser.exit(1, f"check Tasks project: {error}\n")
    print(json.dumps(result, indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_arguments(parser)
    return report(parser, parser.parse_args())


if __name__ == "__main__":
    raise SystemExit(main())
