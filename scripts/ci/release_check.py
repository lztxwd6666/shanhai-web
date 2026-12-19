#!/usr/bin/env python3
"""Local release dry-run checks. Never tags, pushes, publishes, or edits the repo.

Checks, using the standard library only:
- ``moon.mod`` version agrees with ``scripts/shanhai.py version``.
- required release files and ``docs/RELEASING.md`` sections exist.
- ``CHANGELOG.md`` has a non-empty ``Unreleased`` or current-version section.
- the source manifest contains no forbidden sensitive/temporary artifacts and
  no symlink escapes (synthetic ``server/tls/test_fixtures/`` certificates are
  the one allowed ``.pem``/``.key`` location).
- a source archive can be built from that manifest in a private temporary
  directory and includes the required files; the temporary directory is
  removed before exit.

Usage:
    python3 scripts/ci/release_check.py
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REQUIRED_FILES = (
    "moon.mod",
    "README.md",
    "LICENSE",
    "CHANGELOG.md",
    "docs/RELEASING.md",
    "docs/COMPATIBILITY.md",
    "docs/PRODUCTION-READINESS.md",
)
REQUIRED_RELEASING_SECTIONS = (
    "## Cadence",
    "## Release checklist",
    "## Distribution under the no-mooncakes decision",
)
IGNORED_DIRS = {
    ".git", "_build", ".mooncakes", ".claude", "target", "__pycache__",
    ".pytest_cache", ".venv", "node_modules",
}
ALLOWED_CERT_PREFIXES = ("server/tls/test_fixtures/",)
SENSITIVE_NAMES = re.compile(
    r"(?:^|/)(?:\.env(?:\..*)?|credentials(?:\.json)?|"
    r"secrets?(?:\.(?:json|ya?ml|txt))?|id_rsa.*|id_ed25519.*)$",
    re.IGNORECASE,
)
SENSITIVE_SUFFIXES = (".pem", ".key", ".p12", ".pfx", ".p8", ".kdbx", ".jks")
TEMP_NAMES = re.compile(
    r"(?:^|/)(?:coverage\.txt|coverage-full\.txt|.*\.coverage|"
    r"moonbit_coverage_.*\.txt|.*\.tmp|.*\.log|.*\.swp|.*~|\.DS_Store|"
    r".*\.orig|.*\.rej|.*\.pyc)$"
)
VERSION_LINE = re.compile(r'^version\s*=\s*"([^"]+)"', re.MULTILINE)


class ReleaseError(RuntimeError):
    """One release dry-run check failed."""


def walk_manifest(root: Path) -> list[str]:
    files = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(name for name in dirnames if name not in IGNORED_DIRS)
        for name in sorted(filenames):
            relative = (Path(dirpath) / name).relative_to(root).as_posix()
            files.append(relative)
    return files


def moon_version(root: Path) -> str:
    manifest = root / "moon.mod"
    match = VERSION_LINE.search(manifest.read_text(encoding="utf-8"))
    if match is None:
        raise ReleaseError("moon.mod has no version declaration")
    return match.group(1)


def check_version(root: Path) -> str:
    version = moon_version(root)
    script = root / "scripts" / "shanhai.py"
    if not script.is_file():
        raise ReleaseError("scripts/shanhai.py is missing")
    try:
        result = subprocess.run(
            [sys.executable, "-B", str(script), "version"],
            cwd=root, capture_output=True, text=True, timeout=15, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ReleaseError(f"shanhai.py version failed to run: {error}") from error
    if result.returncode:
        raise ReleaseError(
            f"shanhai.py version exited {result.returncode}: {result.stderr.strip()}"
        )
    try:
        reported = json.loads(result.stdout).get("version")
    except (json.JSONDecodeError, AttributeError) as error:
        raise ReleaseError("shanhai.py version did not emit JSON") from error
    if reported != version:
        raise ReleaseError(
            f"moon.mod version {version!r} != shanhai.py version {reported!r}"
        )
    return version


def check_releasing(root: Path) -> None:
    for relative in REQUIRED_FILES:
        if not (root / relative).is_file():
            raise ReleaseError(f"missing required release file: {relative}")
    text = (root / "docs" / "RELEASING.md").read_text(encoding="utf-8")
    headings = {line.strip() for line in text.splitlines()}
    for section in REQUIRED_RELEASING_SECTIONS:
        if section not in headings:
            raise ReleaseError(f"docs/RELEASING.md is missing section: {section}")


def check_changelog(root: Path, version: str) -> None:
    path = root / "CHANGELOG.md"
    if not path.is_file():
        raise ReleaseError("missing required release file: CHANGELOG.md")
    lines = path.read_text(encoding="utf-8").splitlines()
    heading_patterns = (
        re.compile(r"^## Unreleased\s*$"),
        re.compile(rf"^## \[?{re.escape(version)}\]?(?:\s|$)"),
    )
    start = None
    for index, line in enumerate(lines):
        if any(pattern.match(line) for pattern in heading_patterns):
            start = index + 1
            break
    if start is None:
        raise ReleaseError(
            f"CHANGELOG.md has no Unreleased or {version} section"
        )
    body = []
    for line in lines[start:]:
        if line.startswith("## "):
            break
        body.append(line)
    if not any(line.strip() and not line.lstrip().startswith("#") for line in body):
        raise ReleaseError("CHANGELOG.md release section is empty")


def check_manifest(root: Path, files: list[str]) -> None:
    problems = []
    for relative in files:
        path = root / relative
        if path.is_symlink():
            problems.append(f"symlink not allowed in source archive: {relative}")
            continue
        if SENSITIVE_NAMES.search(relative):
            problems.append(f"forbidden sensitive file: {relative}")
            continue
        if TEMP_NAMES.search(relative):
            problems.append(f"forbidden temporary/artifact file: {relative}")
            continue
        if relative.endswith(SENSITIVE_SUFFIXES) and not relative.startswith(ALLOWED_CERT_PREFIXES):
            problems.append(f"forbidden key/certificate file: {relative}")
    for relative in REQUIRED_FILES:
        if relative not in files:
            problems.append(f"missing required release file: {relative}")
    if problems:
        raise ReleaseError("; ".join(problems[:8]) + (
            f" (+{len(problems) - 8} more)" if len(problems) > 8 else ""
        ))


def archive_dry_run(root: Path, files: list[str], version: str) -> tuple[int, int]:
    with tempfile.TemporaryDirectory(prefix="shanhai-release-check-") as directory:
        work = Path(directory)
        manifest = work / f"shanhai-{version}-manifest.txt"
        manifest.write_text("\n".join(sorted(files)) + "\n", encoding="utf-8")
        archive = work / f"shanhai-{version}-src.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            for relative in sorted(files):
                tar.add(root / relative, arcname=f"shanhai-{version}/{relative}", recursive=False)
        size = archive.stat().st_size
        with tarfile.open(archive, "r:gz") as tar:
            names = set(tar.getnames())
        for relative in REQUIRED_FILES:
            if f"shanhai-{version}/{relative}" not in names:
                raise ReleaseError(f"archive is missing required file: {relative}")
        if size <= 0:
            raise ReleaseError("archive dry-run produced an empty archive")
        return len(files), size


def run_checks(root: Path) -> tuple[list[tuple[str, str]], list[str]]:
    checks: list[tuple[str, str]] = []
    failures: list[str] = []
    version = None

    def record(label: str, action) -> bool:
        try:
            detail = action()
            suffix = f": {detail}" if detail is not None else ""
            checks.append(("PASS", f"{label}{suffix}"))
            return True
        except (ReleaseError, OSError, UnicodeError) as error:
            message = str(error)
            checks.append(("FAIL", f"{label}: {message}"))
            failures.append(f"{label}: {message}")
            return False

    def version_action() -> str:
        nonlocal version
        version = check_version(root)
        return version

    record("module version matches shanhai.py version", version_action)
    record("RELEASING.md sections and required files exist", lambda: check_releasing(root))
    record(
        "CHANGELOG.md has a non-empty release section",
        lambda: check_changelog(root, version or moon_version(root)),
    )
    files = walk_manifest(root)

    def manifest_action() -> str:
        check_manifest(root, files)
        return f"{len(files)} files"

    if not record("manifest has no forbidden artifacts", manifest_action):
        checks.append(("SKIP", "source archive dry-run skipped after manifest failure"))
        return checks, failures

    def archive_action() -> str:
        count, size = archive_dry_run(root, files, version or moon_version(root))
        return f"{count} files, {size} bytes, temporary directory removed"

    record("source archive dry-run", archive_action)
    return checks, failures

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="checkout root")
    args = parser.parse_args()
    checks, failures = run_checks(args.root)
    print("=== release dry-run checklist ===")
    for status, message in checks:
        print(f"[{status}] {message}")
    if failures:
        for message in failures:
            print(f"release check: {message}", file=sys.stderr)
        print(f"release check: FAILED ({len(failures)} check(s))", file=sys.stderr)
        return 1
    print("release check: PASS (no tag, push, or publish was performed)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
