#!/usr/bin/env python3
"""Inspect one MoonBit module's local development rebuild inputs on Linux."""
from __future__ import annotations

import argparse
import json
import os
import stat
from dataclasses import asdict, dataclass
from pathlib import Path

DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
IGNORED_DIRS = {"_build", "target", "coverage", "node_modules", "__pycache__"}
MANIFESTS = {"moon.mod", "moon.pkg", "moon.work"}
ENTRY_LIMIT = 20_000
DEPTH_LIMIT = 32


class ScanError(Exception):
    """The requested module cannot be scanned completely within policy."""


@dataclass(frozen=True)
class InputStamp:
    path: str
    size: int
    mtime_ns: int
    ctime_ns: int
    device: int
    inode: int


def _build_input(name: str) -> bool:
    return name in MANIFESTS or (
        name.endswith((".mbt", ".c", ".h"))
        and not name.endswith(("_test.mbt", "_wbtest.mbt"))
    )


def _module_manifest(directory: int) -> os.stat_result | None:
    try:
        return os.stat("moon.mod", dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None


def snapshot(
    root: Path,
    *,
    entry_limit: int = ENTRY_LIMIT,
    depth_limit: int = DEPTH_LIMIT,
) -> tuple[InputStamp, ...]:
    """Take one bounded, metadata-only snapshot of the named module tree."""
    if entry_limit < 1 or depth_limit < 0:
        raise ValueError("entry limit must be positive and depth limit nonnegative")
    remaining = entry_limit
    inputs: list[InputStamp] = []

    def scan(directory: int, prefix: str, depth: int) -> None:
        nonlocal remaining
        with os.scandir(directory) as entries:
            for entry in entries:
                if remaining == 0:
                    raise ScanError(f"scan exceeds the {entry_limit}-entry limit")
                remaining -= 1
                name = entry.name
                if name.startswith(".") or name in IGNORED_DIRS:
                    continue
                path = prefix + name
                if entry.is_dir(follow_symlinks=False):
                    # Open relative to the parent descriptor: a directory
                    # swapped for a symlink is never followed.
                    child = os.open(name, DIRECTORY_FLAGS, dir_fd=directory)
                    try:
                        if _module_manifest(child) is not None:
                            continue
                        if depth == depth_limit:
                            raise ScanError(f"scan exceeds the {depth_limit}-level limit")
                        scan(child, path + "/", depth + 1)
                    finally:
                        os.close(child)
                elif _build_input(name):
                    info = entry.stat(follow_symlinks=False)
                    if stat.S_ISREG(info.st_mode):
                        inputs.append(
                            InputStamp(
                                path,
                                info.st_size,
                                info.st_mtime_ns,
                                info.st_ctime_ns,
                                info.st_dev,
                                info.st_ino,
                            )
                        )

    try:
        directory = os.open(root, DIRECTORY_FLAGS)
    except OSError as error:
        raise ScanError(f"cannot open the module directory: {error}") from error
    try:
        manifest = _module_manifest(directory)
        if manifest is None or not stat.S_ISREG(manifest.st_mode):
            raise ScanError("choose a module directory with a regular moon.mod")
        scan(directory, "", 0)
    except OSError as error:
        raise ScanError(f"could not finish the input scan: {error}") from error
    finally:
        os.close(directory)

    return tuple(sorted(inputs, key=lambda stamp: stamp.path))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, help="MoonBit module directory to inspect")
    args = parser.parse_args()
    try:
        files = snapshot(args.project)
    except ScanError as error:
        parser.exit(1, f"dev inputs: {error}\n")
    print(json.dumps([asdict(stamp) for stamp in files], indent=2))


if __name__ == "__main__":
    main()
