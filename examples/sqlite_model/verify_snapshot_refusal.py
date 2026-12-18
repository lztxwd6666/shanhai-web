"""Check that the SQLite CLI refuses an owned WAL snapshot without writes."""

import hashlib
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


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
        print("Closed WAL snapshot refused by generate --check and migrate --review-copy; inputs unchanged")


if __name__ == "__main__":
    main()
