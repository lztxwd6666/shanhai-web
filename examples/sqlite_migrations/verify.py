"""Check the real read-only CLI against an independently seeded SQLite ledger."""

import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FIRST = "-- First café release\r\nCREATE TABLE notes(id INTEGER PRIMARY KEY);\r\n".encode()
LATER = b"CREATE TABLE work_log(id INTEGER PRIMARY KEY);\n"
LATER_VERSION = "9007199254740993"


def seed(path):
    conn = sqlite3.connect(path)
    try:
        conn.executescript(FIRST.decode())
        conn.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, "
                     "name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        with conn:
            conn.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)",
                         (2, "Original label", hashlib.sha256(FIRST).hexdigest(), 0))
            conn.execute("INSERT INTO notes VALUES (1)")
    finally:
        conn.close()


def preview(path, *steps):
    return subprocess.run(
        [sys.executable, "-B", "scripts/shanhai.py", "migrate", "--sqlite", str(path), *steps],
        cwd=ROOT, capture_output=True, timeout=50,
    )


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-migrate-check-") as directory:
        root = Path(directory)
        snapshot = root / "release copy.sqlite3"
        seed(snapshot)
        original = snapshot.read_bytes()
        first = root / "first version.sql"
        later = root / "later version.sql"
        edited = root / "edited version.sql"
        first.write_bytes(FIRST)
        later.write_bytes(LATER)
        edited.write_bytes(FIRST + b"-- A different reviewed file\n")
        initial_step = ("--step", "2", "Renamed initial migration", str(first))
        pending_step = ("--step", LATER_VERSION, "Work log", str(later))
        expected = {"schema_version": 1, "pending": [{"version": LATER_VERSION, "name": "Work log"}]}

        out = preview(snapshot, *pending_step, *initial_step)
        again = preview(snapshot, *initial_step, *pending_step)
        if out.returncode or again.returncode:
            raise RuntimeError(f"preview failed: {out.stderr!r} {again.stderr!r}")
        if json.loads(out.stdout) != expected or out.stdout != again.stdout:
            raise RuntimeError(f"unexpected or nondeterministic migration review: {out.stdout!r}")
        refused = preview(snapshot, "--step", "2", "Edited", str(edited), *pending_step)
        if refused.returncode != 1 or refused.stdout or b"changed" not in refused.stderr:
            raise RuntimeError(f"modified applied SQL did not refuse preview: {refused!r}")

        no_ledger = root / "fresh.sqlite3"
        fresh_conn = sqlite3.connect(no_ledger)
        try:
            fresh_conn.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
        finally:
            fresh_conn.close()
        fresh_original = no_ledger.read_bytes()
        absent = preview(no_ledger, *initial_step)
        if absent.returncode != 1 or absent.stdout or b"schema_migrations" not in absent.stderr:
            raise RuntimeError(f"missing ledger did not refuse preview: {absent!r}")
        if no_ledger.read_bytes() != fresh_original:
            raise RuntimeError("preview modified the database without a ledger")

        with sqlite3.connect(snapshot.as_uri() + "?mode=ro", uri=True) as conn:
            applied = conn.execute("SELECT version, name, checksum FROM schema_migrations").fetchall()
            note = conn.execute("SELECT id FROM notes").fetchall()
            pending_table = conn.execute(
                "SELECT name FROM sqlite_schema WHERE name = ?", ("work_log",),
            ).fetchone()
        conn.close()
        if applied != [(2, "Original label", hashlib.sha256(FIRST).hexdigest())]:
            raise RuntimeError(f"unexpected ledger after preview: {applied!r}")
        if note != [(1,)] or pending_table is not None:
            raise RuntimeError("database contents changed during preview")
        if first.read_bytes() != FIRST or later.read_bytes() != LATER:
            raise RuntimeError("an input SQL file changed during preview")
        if snapshot.read_bytes() != original or sorted(root.iterdir()) != sorted(
            [snapshot, first, later, edited, no_ledger]
        ):
            raise RuntimeError("preview changed the original SQLite file or created a sidecar")
        print("SQLite migration preview: deterministic pending version; "
              "drift and missing ledger refused; originals unchanged")


if __name__ == "__main__":
    main()
