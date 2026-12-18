"""Preview MoonBit source for one table in an explicit local SQLite snapshot."""
import argparse
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

from new import ROOT

MAX_SNAPSHOT_BYTES = 64 * 1024 * 1024
COPY_CHUNK = 1024 * 1024
HEADER_BYTES = 100
SIDECARS = ("-journal", "-wal", "-shm")
GENERATOR = "examples/sqlite_model/generate"


class GenerateError(ValueError):
    """The requested table model cannot be generated or published."""


def local_path(path: Path) -> Path:
    return path.parent.resolve(strict=True) / path.name


def sidecar_paths(path: Path) -> tuple[Path, ...]:
    return tuple(path.with_name(path.name + ending) for ending in SIDECARS)


def require_no_sidecars(path: Path) -> None:
    for sibling in sidecar_paths(path):
        try:
            sibling.lstat()
        except FileNotFoundError:
            continue
        raise GenerateError("use a quiescent rollback-journal SQLite snapshot without sidecars")


def stamp(info: os.stat_result) -> tuple[int, ...]:
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def copy_snapshot(path: Path, destination: Path) -> None:
    """Copy a bounded ordinary SQLite file, never opening the original with SQLite."""
    require_no_sidecars(path)
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags), "rb") as source:
        before = os.fstat(source.fileno())
        if not stat.S_ISREG(before.st_mode):
            raise GenerateError("SQLite input must be a regular file")
        if before.st_size > MAX_SNAPSHOT_BYTES:
            raise GenerateError("SQLite snapshot exceeds the 64 MiB generation limit")
        header = source.read(HEADER_BYTES)
        if len(header) != HEADER_BYTES or not header.startswith(b"SQLite format 3\0"):
            raise GenerateError("input is not an ordinary SQLite database")
        if header[18:20] != b"\x01\x01":
            raise GenerateError("use a rollback-journal SQLite snapshot; WAL is not supported")
        with destination.open("xb") as snapshot:
            snapshot.write(header)
            left = before.st_size - len(header)
            while left > 0:
                chunk = source.read(min(COPY_CHUNK, left))
                if not chunk:
                    raise GenerateError("SQLite input changed while copying")
                snapshot.write(chunk)
                left -= len(chunk)
            if left < 0 or source.read(1):
                raise GenerateError("SQLite input changed while copying")
        if stamp(before) != stamp(os.fstat(source.fileno())) or stamp(before) != stamp(path.lstat()):
            raise GenerateError("SQLite input changed while copying")
    require_no_sidecars(path)


def render_sqlite(snapshot: Path, table: str, name: str, target: Path) -> bytes:
    try:
        result = subprocess.run(
            ["moon", "run", GENERATOR, "--target", "native", "--frozen", "--deny-warn",
             "--target-dir", str(target), "--", str(snapshot), table, name],
            cwd=ROOT, capture_output=True, timeout=45,
        )
    except subprocess.TimeoutExpired as error:
        raise GenerateError("SQLite generator did not finish within 45 seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise GenerateError(diagnostic or f"native generator exited {result.returncode}")
    if not result.stdout:
        raise GenerateError("native generator emitted no source")
    return result.stdout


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
    parser.add_argument("--table", required=True, help="one STRICT table in the main schema")
    parser.add_argument("--name", required=True, help="MoonBit row type name, e.g. Note")
    parser.add_argument("--output", type=Path, metavar="FILE", help="write a new file instead of stdout")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    try:
        database = local_path(args.sqlite)
        output = None if args.output is None else local_path(args.output)
        if output is not None:
            if output.exists() or output.is_symlink():
                raise GenerateError(f"refusing to overwrite {output}")
            if output in sidecar_paths(database):
                raise GenerateError("output cannot be a SQLite sidecar path")
        with tempfile.TemporaryDirectory(prefix="shanhai-generate-") as temporary:
            snapshot = Path(temporary) / "schema.sqlite3"
            copy_snapshot(database, snapshot)
            source = render_sqlite(snapshot, args.table, args.name, Path(temporary) / "target")
        if output is None:
            sys.stdout.buffer.write(source)
        else:
            publish(output, source)
    except (OSError, GenerateError) as error:
        parser.exit(1, f"generate: {error}\n")
    return 0
