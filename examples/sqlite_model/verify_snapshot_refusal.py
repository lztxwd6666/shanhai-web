"""Rehearse an explicit rollback-journal copy of a closed local WAL fixture."""

from contextlib import closing

import hashlib
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def verify_rollback_copy(source, target, output):
    # Only for this closed, checkpointed fixture with no sidecars. Immutable
    # opens never lock the source or look for changes by concurrent writers.
    uri = source.as_uri() + "?mode=ro&immutable=1"
    target.touch(exist_ok=False)
    with closing(sqlite3.connect(uri, uri=True)) as original:
        with closing(sqlite3.connect(target)) as copy:
            original.backup(copy)
            assert copy.execute("PRAGMA journal_mode=DELETE").fetchone() == ("delete",)
            rows = original.execute("SELECT id FROM notes").fetchall()
            assert rows == copy.execute("SELECT id FROM notes").fetchall() == [(1,)]
    assert target.read_bytes()[18:20] == b"\x01\x01"
    command = [
        sys.executable, "-B", "scripts/shanhai.py", "generate",
        "--sqlite", str(target), "--table", "notes", "--name", "Note",
    ]
    before = target.read_bytes()
    for flag in ("--output", "--check"):
        result = subprocess.run(
            [*command, flag, str(output)], cwd=ROOT,
            timeout=60, capture_output=True, check=True,
        )
        assert not result.stdout and not result.stderr
    assert b'pub(all) struct Note' in output.read_bytes()
    assert target.read_bytes() == before


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-wal-refusal-") as directory:
        root = Path(directory)
        database = root / "notes.sqlite3"
        connection = sqlite3.connect(database)
        try:
            if connection.execute("PRAGMA journal_mode=WAL").fetchone() != ("wal",):
                raise RuntimeError("the fixture could not enable WAL")
            with connection:
                connection.execute("CREATE TABLE notes(id INTEGER PRIMARY KEY) STRICT")
                connection.execute("INSERT INTO notes VALUES (1)")
            checkpoint = connection.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            assert checkpoint == (0, 0, 0)
        finally:
            connection.close()
        if database.read_bytes()[18:20] != b"\x02\x02":
            raise RuntimeError("the closed fixture does not have a WAL header")
        model = root / "note.mbt"
        model.write_text("// keep this file\n", encoding="utf-8")
        sql = root / "first.sql"
        sql.write_text("CREATE TABLE notes(id INTEGER PRIMARY KEY) STRICT;\n", encoding="utf-8")
        destination = root / "reviewed.sqlite3"

        def fingerprint():
            return {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in root.iterdir()}

        before = fingerprint()
        if set(before) != {database.name, model.name, sql.name}:
            raise RuntimeError("the closed fixture unexpectedly has SQLite sidecars")
        commands = [
            ["generate", "--sqlite", str(database), "--table", "notes", "--name", "Note", "--check", str(model)],
            ["migrate", "--sqlite", str(database), "--step", "1", "Create notes", str(sql),
             "--review-copy", str(destination)],
        ]
        for command in commands:
            result = subprocess.run(
                [sys.executable, "-B", "scripts/shanhai.py", *command],
                cwd=ROOT, timeout=10, capture_output=True,
            )
            if result.returncode != 1 or result.stdout or b"WAL is not supported" not in result.stderr:
                raise RuntimeError(f"{command[0]} did not refuse the WAL snapshot: {result.stderr!r}")
            if fingerprint() != before:
                raise RuntimeError(f"{command[0]} changed the fixture or created an output or sidecar")
        rollback = root / "rollback.sqlite3"
        generated = root / "generated_note.mbt"
        verify_rollback_copy(database, rollback, generated)
        after = fingerprint()
        assert set(after) == {*before, rollback.name, generated.name}
        assert {name: after[name] for name in before} == before
        print("Closed WAL refused in place; SQLite backup copy exported and checked without altering inputs")


if __name__ == "__main__":
    main()
