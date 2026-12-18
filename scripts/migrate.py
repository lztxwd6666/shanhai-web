"""Preview pending migrations on an explicit local SQLite snapshot; never apply."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from new import ROOT
from sqlite_snapshot import SnapshotError, copy_snapshot, open_regular, stamp

PREVIEW = "examples/sqlite_migrations"
MAX_STEPS = 64
MAX_NAME_BYTES = 128
MAX_SQL_BYTES = 256 * 1024
MAX_PLAN_SQL_BYTES = 1024 * 1024


class PreviewError(ValueError):
    """The supplied migration plan cannot be reviewed."""


def step_version(text: str) -> int:
    try:
        version = int(text) if len(text) <= 20 else None
    except ValueError:
        version = None
    if version is None or str(version) != text or not -(2**63) <= version < 2**63:
        raise PreviewError("migration version must be a canonical signed 64-bit decimal integer")
    return version


def read_sql(path: Path, limit: int) -> bytes:
    with open_regular(path) as (sql, before):
        if before.st_size > limit:
            raise PreviewError("SQL exceeds the 256 KiB per-step or 1 MiB total limit")
        content = sql.read(limit + 1)
        if len(content) > limit:
            raise PreviewError("SQL exceeds the 256 KiB per-step or 1 MiB total limit")
        if len(content) != before.st_size or stamp(before) != stamp(os.fstat(sql.fileno())):
            raise PreviewError("a migration SQL input changed while reading")
    return content


def read_plan(arguments: list[list[str]]) -> list[dict[str, str]]:
    if not 1 <= len(arguments) <= MAX_STEPS:
        raise PreviewError("provide between 1 and 64 migration steps")
    steps = []
    seen = set()
    left = MAX_PLAN_SQL_BYTES
    for version_text, name, path in arguments:
        version = step_version(version_text)
        if version in seen:
            raise PreviewError(f"duplicate migration version {version}")
        seen.add(version)
        try:
            if not 1 <= len(name.encode("utf-8")) <= MAX_NAME_BYTES:
                raise PreviewError("migration names must be 1 to 128 UTF-8 bytes")
            content = read_sql(Path(path), min(MAX_SQL_BYTES, left))
            sql = content.decode("utf-8")
        except UnicodeError as error:
            raise PreviewError(f"migration {version}: name and SQL must be valid UTF-8") from error
        if "\x00" in sql:
            raise PreviewError(f"migration {version}: SQL must not contain NUL")
        left -= len(content)
        steps.append({"version": version_text, "name": name, "sql": sql})
    return steps


def native_preview(snapshot: Path, plan: Path, target: Path) -> bytes:
    try:
        result = subprocess.run(
            ["moon", "run", PREVIEW, "--target", "native", "--frozen", "--deny-warn",
             "--target-dir", str(target), "--", str(snapshot), str(plan)],
            cwd=ROOT, capture_output=True, timeout=45,
        )
    except subprocess.TimeoutExpired as error:
        raise PreviewError("SQLite migration preview did not finish within 45 seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise PreviewError(diagnostic or f"native migration preview exited {result.returncode}")
    if not result.stdout:
        raise PreviewError("native migration preview emitted no report")
    return result.stdout


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--sqlite", required=True, type=Path, help="existing local SQLite snapshot")
    parser.add_argument(
        "--step", action="append", nargs=3, required=True,
        metavar=("VERSION", "NAME", "SQL_FILE"), help="explicit migration step; repeat for the full plan",
    )


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    try:
        steps = read_plan(args.step)
        with tempfile.TemporaryDirectory(prefix="shanhai-migrate-") as temporary:
            root = Path(temporary)
            snapshot = root / "database.sqlite3"
            copy_snapshot(args.sqlite, snapshot)
            plan = root / "plan.json"
            plan.write_text(json.dumps(steps, ensure_ascii=False), encoding="utf-8")
            report_bytes = native_preview(snapshot, plan, root / "target")
        sys.stdout.buffer.write(report_bytes)
    except (OSError, PreviewError, SnapshotError) as error:
        parser.exit(1, f"migrate: {error}\n")
    return 0
