"""Check the real read-only CLI against an independently seeded SQLite ledger."""

import hashlib
import json
import os
from pathlib import Path
import shutil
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


def preview(path, *steps, env=None):
    return subprocess.run(
        [sys.executable, "-B", "scripts/shanhai.py", "migrate", "--sqlite", str(path), *steps],
        cwd=ROOT, capture_output=True, timeout=50, env=env,
    )


def check_replaced_input(root, *steps):
    original = root / "named-preview.sqlite3"
    replacement = root / "restored-preview.sqlite3"
    seed(original)
    seed(replacement)
    conn = sqlite3.connect(replacement)
    try:
        with conn:
            conn.execute(LATER.decode())
            conn.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)", (
                int(LATER_VERSION), "Work log", hashlib.sha256(LATER).hexdigest(), 0,
            ))
    finally:
        conn.close()
    restored_bytes = replacement.read_bytes()
    tools = root / "fixture-tools"
    tools.mkdir()
    shim = tools / "moon"
    shim.write_text(
        "#!/usr/bin/env python3\n"
        "import os, sys\n"
        "if sys.argv[1:3] == ['run', 'examples/sqlite_migrations']:\n"
        "    os.replace(os.environ['FIXTURE_RESTORED_DB'], os.environ['FIXTURE_NAMED_DB'])\n"
        "os.execv(os.environ['FIXTURE_REAL_MOON'], [os.environ['FIXTURE_REAL_MOON'], *sys.argv[1:]])\n",
        encoding="utf-8",
    )
    shim.chmod(0o700)
    moon = shutil.which("moon")
    if moon is None:
        raise RuntimeError("Moon is required for the migration preview fixture")
    env = dict(
        os.environ, FIXTURE_RESTORED_DB=str(replacement), FIXTURE_NAMED_DB=str(original),
        FIXTURE_REAL_MOON=str(Path(moon).resolve()), PATH=str(tools) + os.pathsep + os.environ["PATH"],
    )
    # Moon is started only after the CLI captures its private copy.
    result = preview(original, *steps, env=env)
    assert not replacement.exists() and original.read_bytes() == restored_bytes
    if result.returncode != 1 or result.stdout or b"source database changed" not in result.stderr:
        raise RuntimeError(f"preview did not report the stale snapshot: {result!r}")
    clean = preview(original, *steps)
    assert clean.returncode == 0 and json.loads(clean.stdout) == {"schema_version": 1, "pending": []}
    assert original.read_bytes() == restored_bytes
    assert sorted(root.iterdir()) == sorted([original, tools])


def check_bootstrap(root, initial_step, pending_step):
    empty_db = root / "empty.sqlite3"
    conn = sqlite3.connect(empty_db)
    try:
        conn.execute("VACUUM")
    finally:
        conn.close()
    original = empty_db.read_bytes()
    assert original.startswith(b"SQLite format 3\0")
    before = sorted(root.iterdir())
    result = preview(empty_db, *pending_step, *initial_step)
    if result.returncode:
        raise RuntimeError(f"empty schema did not preview: {result.stderr!r}")
    assert json.loads(result.stdout) == {
        "schema_version": 1,
        "pending": [
            {"version": "2", "name": "Renamed initial migration"},
            {"version": LATER_VERSION, "name": "Work log"},
        ],
    }
    conn = sqlite3.connect(empty_db.as_uri() + "?mode=ro", uri=True)
    try:
        assert conn.execute("SELECT name FROM main.sqlite_schema").fetchall() == []
    finally:
        conn.close()
    assert empty_db.read_bytes() == original and sorted(root.iterdir()) == before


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
        pending = preview(snapshot, *initial_step, *pending_step, "--exit-code-on-pending")
        if pending.returncode != 3 or pending.stdout != out.stdout or pending.stderr:
            raise RuntimeError(f"expected status 3 and unchanged pending JSON: {pending!r}")
        clean = preview(snapshot, *initial_step, "--exit-code-on-pending")
        if clean.returncode or json.loads(clean.stdout) != {"schema_version": 1, "pending": []}:
            raise RuntimeError(f"expected status 0 and empty pending report: {clean!r}")
        refused = preview(snapshot, "--step", "2", "Edited", str(edited), *pending_step,
                          "--exit-code-on-pending")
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
        check_bootstrap(root, initial_step, pending_step)
        restored = root / "restore"
        restored.mkdir()
        check_replaced_input(restored, *initial_step, *pending_step)
        print("SQLite migration preview: deterministic pending version; "
              "empty schema bootstrap; changed SQL, legacy missing ledger, and replaced input refused; inputs unchanged")


if __name__ == "__main__":
    main()
