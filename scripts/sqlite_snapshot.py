"""Make a bounded private copy of a trusted, quiescent SQLite file."""

from collections.abc import Iterator
from contextlib import contextmanager
import os
from pathlib import Path
import stat
from typing import BinaryIO

MAX_SNAPSHOT_BYTES = 64 * 1024 * 1024
COPY_CHUNK = 1024 * 1024
HEADER_BYTES = 100
SIDECARS = ("-journal", "-wal", "-shm")


class SnapshotError(ValueError):
    """An explicit input cannot be read or used as a quiescent SQLite snapshot."""


def sidecar_paths(path: Path) -> tuple[Path, ...]:
    if not path.name:
        raise SnapshotError("SQLite input must be a regular file")
    return tuple(path.with_name(path.name + ending) for ending in SIDECARS)


def require_no_sidecars(path: Path) -> None:
    for sibling in sidecar_paths(path):
        try:
            sibling.lstat()
        except FileNotFoundError:
            continue
        raise SnapshotError("use a quiescent rollback-journal SQLite snapshot without sidecars")


def stamp(info: os.stat_result) -> tuple[int, ...]:
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


@contextmanager
def open_regular(path: Path) -> Iterator[tuple[BinaryIO, os.stat_result]]:
    """Open an explicit input read-only, without following a final symlink."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode):
            raise SnapshotError("input must be a regular file")
        with os.fdopen(fd, "rb", closefd=False) as source:
            yield source, before
    finally:
        os.close(fd)


def copy_snapshot(path: Path, destination: Path) -> None:
    """Copy a bounded ordinary SQLite file, never opening the original with SQLite."""
    require_no_sidecars(path)
    with open_regular(path) as (source, before):
        if before.st_size > MAX_SNAPSHOT_BYTES:
            raise SnapshotError("SQLite snapshot exceeds the 64 MiB preview limit")
        header = source.read(HEADER_BYTES)
        if len(header) != HEADER_BYTES or not header.startswith(b"SQLite format 3\0"):
            raise SnapshotError("input is not an ordinary SQLite database")
        if header[18:20] != b"\x01\x01":
            raise SnapshotError("use a rollback-journal SQLite snapshot; WAL is not supported")
        with destination.open("xb") as snapshot:
            snapshot.write(header)
            left = before.st_size - len(header)
            while left > 0:
                chunk = source.read(min(COPY_CHUNK, left))
                if not chunk:
                    raise SnapshotError("SQLite input changed while copying")
                snapshot.write(chunk)
                left -= len(chunk)
            if left < 0 or source.read(1):
                raise SnapshotError("SQLite input changed while copying")
        if stamp(before) != stamp(os.fstat(source.fileno())) or stamp(before) != stamp(path.lstat()):
            raise SnapshotError("SQLite input changed while copying")
    require_no_sidecars(path)
