"""Preview, export, or check a typed model for an explicit local SQLite snapshot.

Only SQLite snapshots are accepted here; PostgreSQL and MySQL codegen is
available through live library introspection, not as a CLI backend option.
"""
import argparse
from contextlib import contextmanager
import difflib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from typing import BinaryIO

from moon_env import moon_environment
from new import ROOT
from sqlite_snapshot import (
    COPY_CHUNK, SnapshotError, copy_snapshot, open_regular, require_no_sidecars, sidecar_paths, stamp,
)

GENERATOR = "examples/sqlite_model/generate"
MODEL_DIFFERS = 3
DIFF_MAX_BYTES = 256 * 1024
DIFF_MAX_LINES = 1024


class GenerateError(ValueError):
    """The requested table model cannot be generated, compared, or published."""


def local_path(path: Path) -> Path:
    return path.parent.resolve(strict=True) / path.name


def render_sqlite(snapshot: Path, table: str, name: str, target: Path, *, view: bool = False) -> bytes:
    environment = moon_environment()
    try:
        result = subprocess.run(
            ["moon", "run", GENERATOR, "--target", "native", "--frozen", "--deny-warn",
             "--target-dir", str(target), "--", str(snapshot), table, name, *(["view"] if view else [])],
            cwd=ROOT, capture_output=True, timeout=45, env=environment,
        )
    except subprocess.TimeoutExpired as error:
        raise GenerateError("SQLite generator did not finish within 45 seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise GenerateError(diagnostic or f"native generator exited {result.returncode}")
    if not result.stdout:
        raise GenerateError("native generator emitted no source")
    return format_source(result.stdout, env=environment)


def format_source(source: bytes, *, env: dict[str, str] | None = None) -> bytes:
    """Use the installed MoonBit formatter without touching any model file."""
    try:
        result = subprocess.run(
            ["moonfmt", "-"], input=source, capture_output=True, timeout=10, env=env,
        )
    except FileNotFoundError as error:
        raise GenerateError("moonfmt not found on PATH; use the MoonBit toolchain bin directory") from error
    except subprocess.TimeoutExpired as error:
        raise GenerateError("MoonBit formatting did not finish within 10 seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise GenerateError(diagnostic or f"moonfmt exited {result.returncode}")
    if not result.stdout:
        raise GenerateError("moonfmt emitted no source")
    return result.stdout


def model_source(database: Path, table: str, name: str, *, view: bool = False) -> bytes:
    with tempfile.TemporaryDirectory(prefix="shanhai-generate-") as temporary:
        snapshot = Path(temporary) / "schema.sqlite3"
        before = stamp(database.lstat())
        copy_snapshot(database, snapshot)
        rendered = render_sqlite(snapshot, table, name, Path(temporary) / "target",
                                 **({"view": True} if view else {}))
        if stamp(database.lstat()) != before:
            raise SnapshotError("SQLite input changed while rendering; use a stable snapshot")
        require_no_sidecars(database)
        return rendered


def same_bytes(current: BinaryIO, current_size: int, generated: bytes) -> bool:
    if current_size != len(generated):
        return False
    for start in range(0, len(generated), COPY_CHUNK):
        chunk = generated[start:start + COPY_CHUNK]
        if current.read(len(chunk)) != chunk:
            return False
    return True


@contextmanager
def comparable_model(database: Path, path: Path):
    if path == database or path in sidecar_paths(database):
        raise GenerateError("comparison requires a model file, not the SQLite snapshot or its sidecar")
    with open_regular(path) as (current, before):
        if os.path.samestat(before, database.lstat()):
            raise GenerateError("comparison requires a model file, not another name for the SQLite snapshot")
        yield current, before
        after = os.fstat(current.fileno())
        if stamp(before) != stamp(after) or stamp(before) != stamp(path.lstat()):
            raise GenerateError("model file changed during comparison; try again")


def check_model(database: Path, path: Path, table: str, name: str, *, view: bool = False) -> bool:
    with comparable_model(database, path) as (current, before):
        generated = model_source(database, table, name, **({"view": True} if view else {}))
        return same_bytes(current, before.st_size, generated)


def diff_lines(source: bytes) -> list[bytes]:
    tail = bool(source) and not source.endswith(b"\n")
    if len(source) > DIFF_MAX_BYTES or source.count(b"\n") + tail > DIFF_MAX_LINES:
        raise GenerateError("--diff requires models up to 256 KiB and 1024 lines each; use --check")
    try:
        source.decode("utf-8")
    except UnicodeDecodeError as error:
        raise GenerateError("--diff requires UTF-8 model source; use --check for byte comparison") from error
    if any(byte < 32 and byte not in (9, 10, 13) or byte == 127 for byte in source):
        raise GenerateError("--diff requires text without control characters other than tab and line breaks")
    parts = source.split(b"\n")
    lines = [part + b"\n" for part in parts[:-1]]
    if tail:
        lines.append(parts[-1])
    return lines


def unified_model_diff(existing: bytes, generated: bytes) -> bytes:
    old, new = diff_lines(existing), diff_lines(generated)
    records = difflib.diff_bytes(
        difflib.unified_diff, old, new, fromfile=b"existing model", tofile=b"generated model",
    )
    return b"".join(line if line.endswith(b"\n") else line + b"\n\\ No newline at end of file\n"
                    for line in records)


def diff_model(database: Path, path: Path, table: str, name: str, *, view: bool = False) -> bytes:
    before_source = stamp(database.lstat())
    with comparable_model(database, path) as (current, before):
        if before.st_size > DIFF_MAX_BYTES:
            raise GenerateError("--diff requires models up to 256 KiB and 1024 lines each; use --check")
        existing = current.read(DIFF_MAX_BYTES + 1)
        generated = model_source(database, table, name, **({"view": True} if view else {}))
        difference = unified_model_diff(existing, generated)
        if stamp(database.lstat()) != before_source:
            raise SnapshotError("SQLite input changed during comparison; use a stable snapshot")
        require_no_sidecars(database)
    return difference


def publish(output: Path, source: bytes) -> None:
    """Install a complete source file with an exclusive link in the destination directory."""
    with tempfile.NamedTemporaryFile(prefix=".shanhai-generate-", dir=output.parent) as staged:
        staged.write(source)
        staged.flush()
        try:
            os.link(staged.name, output, follow_symlinks=False)
        except FileExistsError as error:
            raise GenerateError(f"refusing to overwrite {output}") from error


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--sqlite", required=True, type=Path, help="existing local SQLite snapshot")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--table", help="one STRICT table in the main schema")
    source.add_argument("--view", help="one main-schema view; emit only a read-only model")
    parser.add_argument("--name", required=True, help="MoonBit row type name, e.g. Note")
    destination = parser.add_mutually_exclusive_group()
    destination.add_argument("--output", type=Path, metavar="FILE", help="write a new file instead of stdout")
    destination.add_argument("--check", type=Path, metavar="FILE", help="compare an existing model without writing")
    destination.add_argument("--diff", type=Path, metavar="FILE", help="show a bounded unified diff without writing")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    try:
        database = local_path(args.sqlite)
        relation = args.view if args.view is not None else args.table
        mode = {"view": True} if args.view is not None else {}
        if args.diff is not None:
            difference = diff_model(database, local_path(args.diff), relation, args.name, **mode)
            if difference:
                sys.stdout.buffer.write(difference)
                return MODEL_DIFFERS
            return 0
        if args.check is not None:
            existing = local_path(args.check)
            if not check_model(database, existing, relation, args.name, **mode):
                parser.exit(MODEL_DIFFERS, f"generate: model differs from the current SQLite source: {existing}\n")
            return 0
        output = None if args.output is None else local_path(args.output)
        if output is not None:
            if output.exists() or output.is_symlink():
                raise GenerateError(f"refusing to overwrite {output}")
            if output in sidecar_paths(database):
                raise GenerateError("output cannot be a SQLite sidecar path")
        source = model_source(database, relation, args.name, **mode)
        if output is None:
            sys.stdout.buffer.write(source)
        else:
            publish(output, source)
    except (OSError, GenerateError, SnapshotError) as error:
        parser.exit(1, f"generate: {error}\n")
    return 0
