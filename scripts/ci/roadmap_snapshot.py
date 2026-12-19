#!/usr/bin/env python3
"""Check or refresh the docs/ROADMAP.md top status snapshot.

Counted deterministically from the checkout with the standard library only
(no network, no generated cache):

- packages: ``moon.pkg`` manifests outside ignored build/vendor directories.
- non-test MoonBit lines: total lines in ``*.mbt`` excluding ``*_test.mbt`` and
  ``*_wbtest.mbt`` (rounded to thousands with ``~Nk``).
- pub symbols: ``pub``/``pub(all)`` declaration lines in each package's
  tracked ``pkg.generated.mbti``, excluding ``pub impl`` lines.
- test files: ``*_test.mbt`` and ``*_wbtest.mbt``. ``testkit/testkit.mbt`` is
  a library file despite containing "test", so a bare ``*test*.mbt`` glob
  would over-count it; the suffix rule matches the historical snapshot.

The native test *count* cannot be derived from files. It is maintained from a
measured ``moon test --target native`` output by the release checklist and CI.
``--write --test-count N`` stores that measured count; ``--check --test-count
N`` verifies it. Without a supplied count, the script leaves only that field
unverified and prints a note; every file-derived field is always checked.

Usage:
    python3 scripts/ci/roadmap_snapshot.py --check
    python3 scripts/ci/roadmap_snapshot.py --write --test-count 2395
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ROADMAP = ROOT / "docs" / "ROADMAP.md"
IGNORED_DIRS = {
    ".git", "_build", ".mooncakes", ".claude", "target", "__pycache__",
    ".pytest_cache", ".venv", "node_modules",
}
CODEBASE_ROW = re.compile(
    r"^\| Codebase \| (\d+) packages, ~(\d+)k non-test MoonBit lines, "
    r"([\d,]+) `pub` symbols \|$"
)
VERIFY_ROW = re.compile(
    r"^\| Verification \| ([\d,]+) tests on native; (\d+) test files; "
    r"native and selected-wasm `--deny-warn` checks \|$"
)
PUB_LINE = re.compile(r"^pub(?:\(all\))? ")


def walk_files(root: Path):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(name for name in dirnames if name not in IGNORED_DIRS)
        for name in sorted(filenames):
            yield Path(dirpath) / name


def is_test_mbt(path: Path) -> bool:
    return path.name.endswith("_test.mbt") or path.name.endswith("_wbtest.mbt")


def compute(root: Path) -> dict[str, int]:
    packages = test_files = non_test_lines = pub_symbols = 0
    for path in walk_files(root):
        name = path.name
        if name == "moon.pkg":
            packages += 1
        elif name == "pkg.generated.mbti":
            for line in path.read_text(encoding="utf-8").splitlines():
                if PUB_LINE.match(line) and not line.startswith("pub impl "):
                    pub_symbols += 1
        elif name.endswith(".mbt"):
            if is_test_mbt(path):
                test_files += 1
            else:
                non_test_lines += len(path.read_text(encoding="utf-8").splitlines())
    return {
        "packages": packages,
        "non_test_lines": non_test_lines,
        "lines_k": (non_test_lines + 500) // 1000,
        "pub_symbols": pub_symbols,
        "test_files": test_files,
    }


def parse_snapshot(text: str) -> dict[str, int]:
    values: dict[str, int] = {}
    for line in text.splitlines():
        codebase = CODEBASE_ROW.match(line)
        if codebase:
            values["packages"] = int(codebase.group(1))
            values["lines_k"] = int(codebase.group(2))
            values["pub_symbols"] = int(codebase.group(3).replace(",", ""))
            continue
        verify = VERIFY_ROW.match(line)
        if verify:
            values["test_count"] = int(verify.group(1).replace(",", ""))
            values["test_files"] = int(verify.group(2))
    return values


def render(codebase: dict[str, int], test_count: int) -> tuple[str, str]:
    return (
        f"| Codebase | {codebase['packages']} packages, "
        f"~{codebase['lines_k']}k non-test MoonBit lines, "
        f"{codebase['pub_symbols']:,} `pub` symbols |",
        f"| Verification | {test_count:,} tests on native; "
        f"{codebase['test_files']} test files; native and selected-wasm "
        "`--deny-warn` checks |",
    )


def check(root: Path, roadmap: Path, test_count: int | None) -> int:
    values = compute(root)
    text = roadmap.read_text(encoding="utf-8")
    snapshot = parse_snapshot(text)
    print(
        "current: "
        f"packages={values['packages']} "
        f"non_test_lines={values['non_test_lines']} (~{values['lines_k']}k) "
        f"pub_symbols={values['pub_symbols']} "
        f"test_files={values['test_files']}"
        + (f" test_count={test_count}" if test_count is not None else "")
    )
    problems = []
    for key in ("packages", "lines_k", "pub_symbols", "test_files"):
        if key not in snapshot:
            problems.append(f"snapshot row missing field: {key}")
        elif snapshot[key] != values[key]:
            problems.append(
                f"{key}: roadmap has {snapshot[key]}, tree has {values[key]}"
            )
    if test_count is not None:
        if "test_count" not in snapshot:
            problems.append("snapshot row missing field: test_count")
        elif snapshot["test_count"] != test_count:
            problems.append(
                f"test_count: roadmap has {snapshot['test_count']}, "
                f"supplied {test_count}"
            )
    else:
        noted = snapshot.get("test_count", "unknown")
        print(
            f"note: test count ({noted}) comes from `moon test --target native` "
            "output; pass --test-count N to verify it"
        )
    if problems:
        for problem in problems:
            print(f"roadmap snapshot: {problem}", file=sys.stderr)
        print(
            "roadmap snapshot: FAILED; regenerate with "
            f"`python3 {Path(__file__).relative_to(ROOT)} --write --test-count N`",
            file=sys.stderr,
        )
        return 1
    print("roadmap snapshot: ok")
    return 0


def write(root: Path, roadmap: Path, test_count: int | None) -> int:
    values = compute(root)
    text = roadmap.read_text(encoding="utf-8")
    snapshot = parse_snapshot(text)
    if test_count is None:
        if "test_count" not in snapshot:
            print(
                "roadmap snapshot: --write needs --test-count when the roadmap "
                "has no existing test count",
                file=sys.stderr,
            )
            return 1
        test_count = snapshot["test_count"]
        print(f"preserving measured test count {test_count:,}; "
              "pass --test-count N to refresh it from moon test output")
    codebase_line, verify_line = render(values, test_count)
    lines = text.splitlines()
    updated_codebase = updated_verify = False
    for index, line in enumerate(lines):
        if CODEBASE_ROW.match(line):
            lines[index] = codebase_line
            updated_codebase = True
        elif VERIFY_ROW.match(line):
            lines[index] = verify_line
            updated_verify = True
    if not (updated_codebase and updated_verify):
        print(
            "roadmap snapshot: could not find the snapshot rows in " + str(roadmap),
            file=sys.stderr,
        )
        return 1
    roadmap.write_text("\n".join(lines) + ("\n" if text.endswith("\n") else ""), encoding="utf-8")
    print(f"wrote {roadmap}: {codebase_line}")
    print(f"wrote {roadmap}: {verify_line}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="verify the snapshot (default)")
    mode.add_argument("--write", action="store_true", help="refresh the snapshot rows")
    parser.add_argument("--test-count", type=int, help="measured `moon test --target native` count")
    parser.add_argument("--root", type=Path, default=ROOT, help="checkout root")
    parser.add_argument("--roadmap", type=Path, help="ROADMAP.md path (default <root>/docs/ROADMAP.md)")
    args = parser.parse_args()
    if args.test_count is not None and args.test_count <= 0:
        parser.error("--test-count must be positive")
    roadmap = args.roadmap or (args.root / "docs" / "ROADMAP.md")
    try:
        if args.write:
            return write(args.root, roadmap, args.test_count)
        return check(args.root, roadmap, args.test_count)
    except (OSError, UnicodeError) as error:
        print(f"roadmap snapshot: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
