#!/usr/bin/env python3
"""Inspect one MoonBit module's local development rebuild inputs on Linux."""
from __future__ import annotations

import argparse
import io
import json
import os
import stat
from dataclasses import asdict, dataclass, fields
from pathlib import Path

DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
IGNORED_DIRS = {"_build", "target", "coverage", "node_modules", "__pycache__"}
MANIFESTS = {"moon.mod", "moon.pkg", "moon.work"}
TEST_SUFFIXES = ("_test.mbt", "_wbtest.mbt", ".mbt.md")
TEST_SNAPSHOT_FORMAT = "shanhai.test-inputs.v1"
ENTRY_LIMIT = 20_000
DEPTH_LIMIT = 32
BASELINE_BYTE_LIMIT = 16 * 1024 * 1024
REBUILD_NEEDED = 3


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


def _tracked_input(name: str, include_tests: bool) -> bool:
    if name.endswith(TEST_SUFFIXES):
        return include_tests
    return name in MANIFESTS or name.endswith((".mbt", ".c", ".h"))


def _manifest(directory: int, name: str) -> os.stat_result | None:
    try:
        return os.stat(name, dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None


def snapshot(
    root: Path,
    *,
    include_tests: bool = False,
    entry_limit: int = ENTRY_LIMIT,
    depth_limit: int = DEPTH_LIMIT,
    descend_into: frozenset[str] | None = None,
) -> tuple[InputStamp, ...]:
    """Take a bounded snapshot, optionally descending only into named relative directories."""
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
                    if descend_into is not None and path not in descend_into:
                        continue
                    # Open relative to the parent descriptor: a directory
                    # swapped for a symlink is never followed.
                    child = os.open(name, DIRECTORY_FLAGS, dir_fd=directory)
                    try:
                        if _manifest(child, "moon.mod") is not None:
                            continue
                        if depth == depth_limit:
                            raise ScanError(f"scan exceeds the {depth_limit}-level limit")
                        scan(child, path + "/", depth + 1)
                    finally:
                        os.close(child)
                elif name == "moon.pkg.json" and entry.is_file(follow_symlinks=False):
                    # Current Moon uses a regular modern manifest if both
                    # exist, but cannot discover a legacy-only package.
                    modern = _manifest(directory, "moon.pkg")
                    if modern is None or not stat.S_ISREG(modern.st_mode):
                        raise ScanError(f"{path!r}: legacy package manifest; convert it to moon.pkg")
                elif _tracked_input(name, include_tests):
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
        manifest = _manifest(directory, "moon.mod")
        if manifest is None or not stat.S_ISREG(manifest.st_mode):
            raise ScanError("choose a module directory with a regular moon.mod")
        scan(directory, "", 0)
    except OSError as error:
        raise ScanError(f"could not finish the input scan: {error}") from error
    finally:
        os.close(directory)

    if not any(item.path == "moon.mod" for item in inputs):
        raise ScanError("regular moon.mod disappeared during the input scan")
    return tuple(sorted(inputs, key=lambda stamp: stamp.path))


def encode_snapshot(inputs: tuple[InputStamp, ...], *, include_tests: bool = False) -> str:
    """Render only snapshots that the baseline reader can accept by size."""
    rows = [asdict(stamp) for stamp in inputs]
    document = {"format": TEST_SNAPSHOT_FORMAT, "inputs": rows} if include_tests else rows
    encoders = (
        json.JSONEncoder(ensure_ascii=True, indent=2),
        json.JSONEncoder(ensure_ascii=True, separators=(",", ":")),
    )
    for encoder in encoders:
        with io.StringIO() as output:
            for chunk in encoder.iterencode(document):
                # Escaped JSON is ASCII. Include the final stdout newline.
                if output.tell() + len(chunk) + 1 > BASELINE_BYTE_LIMIT:
                    break
                output.write(chunk)
            else:
                return output.getvalue()
    raise ScanError("snapshot exceeds the 16 MiB baseline limit even in compact form")


def _baseline_object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ScanError("baseline contains duplicate JSON fields")
    return fields


def _baseline_integer(digits: str) -> int:
    if len(digits) > 32:
        raise ScanError("baseline contains an oversized integer")
    return int(digits)


def load_baseline(path: Path, *, include_tests: bool = False) -> tuple[InputStamp, ...]:
    """Read a bounded snapshot written by this tool, without following links."""
    try:
        if not stat.S_ISREG(path.lstat().st_mode):
            raise ScanError("baseline must be a regular file")
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        with os.fdopen(os.open(path, flags), "rb") as source:
            info = os.fstat(source.fileno())
            if not stat.S_ISREG(info.st_mode):
                raise ScanError("baseline must be a regular file")
            if info.st_size > BASELINE_BYTE_LIMIT:
                raise ScanError("baseline exceeds the 16 MiB limit")
            data = source.read(BASELINE_BYTE_LIMIT + 1)
            if len(data) > BASELINE_BYTE_LIMIT:
                raise ScanError("baseline exceeds the 16 MiB limit")
    except OSError as error:
        raise ScanError(f"cannot read baseline: {error}") from error

    try:
        document = json.loads(
            data.decode("utf-8"),
            object_pairs_hook=_baseline_object,
            parse_int=_baseline_integer,
        )
    except (ValueError, RecursionError) as error:
        raise ScanError("baseline must be a valid JSON input snapshot") from error
    if isinstance(document, dict) and document.get("format") == TEST_SNAPSHOT_FORMAT:
        if not include_tests:
            raise ScanError("test-aware snapshot; compare this baseline with --include-tests")
        if document.keys() != {"format", "inputs"}:
            raise ScanError("invalid test-aware snapshot fields; capture a new baseline")
        rows = document["inputs"]
    elif include_tests:
        raise ScanError("expected a test-aware snapshot; capture a baseline with --include-tests")
    else:
        rows = document
    if not isinstance(rows, list) or len(rows) > ENTRY_LIMIT:
        raise ScanError("baseline must be a JSON array of up to 20,000 input records")

    records = []
    names = {field.name for field in fields(InputStamp)}
    seen: set[str] = set()
    for row in rows:
        if not isinstance(row, dict) or row.keys() != names:
            raise ScanError("baseline contains an invalid input record")
        name = row["path"]
        if (
            not isinstance(name, str)
            or "\x00" in name
            or any(piece in {"", ".", ".."} for piece in name.split("/"))
            or any(type(row[key]) is not int for key in names - {"path"})
            or any(row[key] < 0 for key in ("size", "device", "inode"))
        ):
            raise ScanError("baseline contains an invalid input record")
        if name in seen:
            raise ScanError("baseline contains a duplicate input path")
        seen.add(name)
        records.append(InputStamp(**row))
    if "moon.mod" not in seen:
        raise ScanError("baseline does not include a moon.mod input")
    return tuple(records)


def rebuild_plan(
    baseline: tuple[InputStamp, ...], current: tuple[InputStamp, ...]
) -> dict[str, object]:
    """Compare tracked metadata without starting or authorizing a build."""
    before = {entry.path: entry for entry in baseline}
    after = {entry.path: entry for entry in current}
    added = sorted(after.keys() - before.keys())
    removed = sorted(before.keys() - after.keys())
    changed = sorted(
        path for path in before.keys() & after.keys() if before[path] != after[path]
    )
    return {
        "rebuild": bool(added or changed or removed),
        "added": added,
        "changed": changed,
        "removed": removed,
    }


def add_test_profile_argument(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--include-tests", action="store_true",
        help="track MoonBit tests and .mbt.md doctest inputs using a separate baseline format",
    )


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("project", type=Path, help="MoonBit module directory to inspect")
    add_test_profile_argument(parser)
    parser.add_argument(
        "--plan-against", type=Path, metavar="SNAPSHOT",
        help="print a rebuild decision against a saved snapshot; never builds",
    )
    parser.add_argument(
        "--exit-code-on-change", action="store_true",
        help="with --plan-against, exit 3 when tracked inputs changed",
    )


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    if args.exit_code_on_change and args.plan_against is None:
        parser.error("--exit-code-on-change requires --plan-against")
    status = 0
    try:
        if args.plan_against is None:
            current = snapshot(args.project, include_tests=args.include_tests)
            output = encode_snapshot(current, include_tests=args.include_tests)
        else:
            baseline = load_baseline(args.plan_against, include_tests=args.include_tests)
            result = rebuild_plan(baseline, snapshot(args.project, include_tests=args.include_tests))
            if args.exit_code_on_change and result["rebuild"]:
                status = REBUILD_NEEDED
            output = json.dumps(result, indent=2)
    except ScanError as error:
        parser.exit(1, f"dev inputs: {error}\n")
    print(output)
    return status


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_arguments(parser)
    return report(parser, parser.parse_args())


if __name__ == "__main__":
    raise SystemExit(main())
