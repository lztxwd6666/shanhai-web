"""Read an exact, bounded main-schema catalog from a private SQLite copy."""

from contextlib import closing
from pathlib import Path

from migration_copy import CopyError
from sqlite_snapshot import MAX_SNAPSHOT_BYTES

MAX_OBJECTS = 256
MAX_DECLARATION_BYTES = 64 * 1024


def read_catalog(snapshot: Path) -> list[tuple[str, str, str, str | None]]:
    try:
        import sqlite3
    except ImportError as error:
        raise CopyError("--expect-schema requires Python SQLite support") from error
    if snapshot.stat().st_size > MAX_SNAPSHOT_BYTES:
        raise CopyError("schema acceptance requires a SQLite copy at most 64 MiB")
    try:
        with closing(sqlite3.connect(snapshot.as_uri() + "?mode=ro", uri=True)) as database:
            rows = database.execute(
                "SELECT type,name,tbl_name,"
                " CASE WHEN length(CAST(sql AS BLOB)) <= ? THEN sql END,"
                " sql IS NULL OR length(CAST(sql AS BLOB)) <= ?"
                " FROM main.sqlite_schema ORDER BY type,name,tbl_name LIMIT ?",
                (MAX_DECLARATION_BYTES, MAX_DECLARATION_BYTES, MAX_OBJECTS + 1),
            ).fetchall()
    except sqlite3.Error as error:
        raise CopyError("cannot read SQLite schema for acceptance") from error
    if len(rows) > MAX_OBJECTS or not all(row[4] for row in rows):
        raise CopyError("SQLite schema exceeds the acceptance limits")
    return [row[:4] for row in rows]
