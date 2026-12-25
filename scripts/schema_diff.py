"""Preview one supported SQLite STRICT column addition, never apply it."""

import argparse
from contextlib import closing
from pathlib import Path
import re
import tempfile

from migration_copy import CopyError, check_source, named_path
from sqlite_snapshot import SnapshotError, copy_snapshot, stamp

MAX_OBJECTS = 256
MAX_COLUMNS = 128
MAX_DDL = 64 * 1024
KINDS = {"INT", "INTEGER", "REAL", "TEXT", "BLOB"}


class DiffError(ValueError):
    """The snapshots do not show one supported additive change."""


def bare_name(name: str) -> bool:
    return (re.fullmatch(r"[a-z_][a-z0-9_]{0,62}", name) is not None
            and not name.startswith("sqlite_"))


def inspect(snapshot: Path, table: str):
    import sqlite3

    with closing(sqlite3.connect(snapshot.as_uri() + "?mode=ro", uri=True)) as db:
        flags = db.execute(
            "SELECT wr, strict FROM pragma_table_list WHERE schema='main' AND name=? AND type='table'",
            (table,),
        ).fetchone()
        if flags is None or flags[1] != 1:
            raise DiffError("select one ordinary STRICT table in both snapshots")
        objects = db.execute(
            "SELECT type, name, tbl_name, CASE WHEN length(CAST(sql AS BLOB)) <= ? THEN sql END, "
            "sql IS NULL OR length(CAST(sql AS BLOB)) <= ? "
            "FROM main.sqlite_schema ORDER BY type, name, tbl_name LIMIT ?",
            (MAX_DDL, MAX_DDL, MAX_OBJECTS + 1),
        ).fetchall()
        if len(objects) > MAX_OBJECTS or not all(row[4] for row in objects):
            raise DiffError("SQLite schema exceeds the preview limits")
        selected = [row[3] for row in objects if row[:3] == ("table", table, table)]
        if len(selected) != 1 or selected[0] is None:
            raise DiffError("selected table needs an ordinary catalog declaration")
        others = [row[:4] for row in objects if row[:3] != ("table", table, table)]
        columns = db.execute(
            'SELECT cid, name, type, "notnull", dflt_value, pk, hidden '
            "FROM pragma_table_xinfo(?, 'main') ORDER BY cid LIMIT ?",
            (table, MAX_COLUMNS + 1),
        ).fetchall()
        if not 0 < len(columns) <= MAX_COLUMNS:
            raise DiffError("SQLite column count exceeds the preview limits")
        return flags, others, selected[0], columns


def column_definition(kind: str, required: int, default: str | None) -> str:
    if not required and default is None:
        return kind
    if (required == 1 and kind in {"INT", "INTEGER"} and default is not None
            and len(default) <= 20 and re.fullmatch(r"0|-?[1-9][0-9]*", default)
            and -(2**63) <= int(default) < 2**63):
        return f"{kind} NOT NULL DEFAULT {default}"
    raise DiffError(
        "new column must be nullable without a default, or NOT NULL INT/INTEGER with a literal Int64 default"
    )


def verified_addition(source: Path, table: str, column: str, definition: str, target_ddl: str) -> str:
    import sqlite3

    # xinfo omits column collations and constraints. A textual insertion can
    # silently move one to the new column. Let SQLite choose the insertion
    # point on an ephemeral copy; never run ALTER against either input path.
    with closing(sqlite3.connect(":memory:")) as candidate:
        with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as baseline:
            baseline.backup(candidate)
        # SQLite preserves identifier spelling in sqlite_schema. If the
        # target contains the quoted name, that spelling might be the new
        # column or merely a reference elsewhere; only exact replay decides.
        quoted = f'"{column}"'
        for spelling in ((quoted, column) if quoted in target_ddl else (column,)):
            statement = f'ALTER TABLE main."{table}" ADD COLUMN {spelling} {definition};'
            candidate.execute("BEGIN")
            candidate.execute(statement)
            actual = candidate.execute(
                "SELECT sql FROM main.sqlite_schema WHERE type='table' AND name=?", (table,),
            ).fetchone()
            if actual == (target_ddl,):
                return statement
            candidate.rollback()
    raise DiffError("table declaration must differ by the exact SQLite ALTER addition")


def preview(source: Path, target: Path, table: str) -> str:
    base_flags, base_objects, _, base_columns = inspect(source, table)
    next_flags, next_objects, next_ddl, next_columns = inspect(target, table)
    if (base_flags != next_flags or base_objects != next_objects
            or next_columns[:-1] != base_columns):
        raise DiffError("only one appended column is supported; other schema must match exactly")
    position, column, kind, required, default, key, hidden = next_columns[-1]
    if (position != len(base_columns) or not bare_name(column) or kind not in KINDS
            or key or hidden):
        raise DiffError("new column must be an ordinary bare-name scalar")
    definition = column_definition(kind, required, default)
    return verified_addition(source, table, column, definition, next_ddl)


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--from", dest="source", type=Path, required=True, help="baseline SQLite snapshot")
    parser.add_argument("--to", dest="target", type=Path, required=True, help="desired SQLite snapshot")
    parser.add_argument("--table", required=True, help="one ordinary bare lowercase STRICT table")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    if not bare_name(args.table) or args.table == "schema_migrations":
        parser.error("--table must name one ordinary bare lowercase application table")
    try:
        import sqlite3
    except ImportError:
        parser.exit(1, "schema-diff: Python SQLite support is required\n")
    if sqlite3.sqlite_version_info < (3, 37, 0):
        parser.exit(1, "schema-diff: Python SQLite 3.37 or newer is required\n")
    try:
        sources = [named_path(args.source), named_path(args.target)]
        stamps = [stamp(path.lstat()) for path in sources]
        with tempfile.TemporaryDirectory(prefix="shanhai-schema-diff-") as temporary:
            copies = [Path(temporary) / name for name in ("from.sqlite3", "to.sqlite3")]
            for original, copy in zip(sources, copies, strict=True):
                copy_snapshot(original, copy)
            sql = preview(*copies, args.table)
            for original, initial in zip(sources, stamps, strict=True):
                check_source(original, initial)
    except (OSError, CopyError, SnapshotError, DiffError, sqlite3.Error) as error:
        parser.exit(1, f"schema-diff: {error}\n")
    print(sql)
    return 0
