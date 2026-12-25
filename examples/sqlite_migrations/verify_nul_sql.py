"""Read real migration SQL files with MoonBit and inspect a disposable ledger."""
from contextlib import closing
import hashlib
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from new import checkout_metadata, tasks_manifest, tasks_workspace_manifest
from moon_env import moon_environment

FIRST = b"CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT;"
PREFIX = b"INSERT INTO notes VALUES (2, 'first append');"
SUFFIX = b"INSERT INTO notes VALUES (3, 'second append');"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def seed(database):
    with closing(sqlite3.connect(database)) as conn, conn:
        conn.executescript(FIRST.decode("ascii"))
        conn.execute("INSERT INTO notes VALUES (1, 'existing')")
        conn.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, "
                     "name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        conn.execute("INSERT INTO schema_migrations VALUES (1, 'Initial', ?, 0)", (digest(FIRST),))


def read(database):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
        return (
            conn.execute("SELECT id,body FROM notes ORDER BY id").fetchall(),
            conn.execute("SELECT version,checksum FROM schema_migrations ORDER BY version").fetchall(),
        )


def fixture_runner(root):
    project = root / "runner"
    project.mkdir()
    (project / "moon.mod").write_text(
        tasks_manifest(project.name, checkout_metadata(ROOT)["version"]), encoding="utf-8",
    )
    (project / "moon.work").write_text(tasks_workspace_manifest(project), encoding="utf-8")
    (project / "moon.pkg").write_text('''supported_targets = "-all+native"

import {
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
  "lztxwd6666/shanhai-web/db",
}

pkgtype(kind: "executable")
''', encoding="utf-8")
    shutil.copyfile(Path(__file__).with_name("sql_file_runner.mbt.in"), project / "main.mbt")
    return project


def run(project, database, first, next_step, env):
    return subprocess.run(
        ["moon", "run", ".", "--target", "native", "--frozen", "--deny-warn", "--",
         str(database), str(first), str(next_step)],
        cwd=project, env=env, capture_output=True, timeout=50,
    )


def verify(root):
    source = root / "source.sqlite3"
    seed(source)
    source_bytes = source.read_bytes()
    working = root / "working.sqlite3"
    shutil.copyfile(source, working)
    first = root / "first.sql"
    first.write_bytes(FIRST)
    malformed = root / "malformed.sql"
    bad_sql = PREFIX + b"\0" + SUFFIX
    malformed.write_bytes(bad_sql)
    cleaned = root / "clean.sql"
    good_sql = PREFIX + b"\n" + SUFFIX
    cleaned.write_bytes(good_sql)
    project = fixture_runner(root)
    env = moon_environment()

    rejected = run(project, working, first, malformed, env)
    observed = read(working)
    before_rows, before_ledger = [(1, "existing")], [(1, digest(FIRST))]
    assert (rejected.returncode, rejected.stdout) == (1, b""), (rejected, observed)
    assert b"migration 2 failed: step: SQL contains a NUL byte" in rejected.stderr, rejected.stderr
    assert observed == (before_rows, before_ledger), observed

    retry = run(project, working, first, cleaned, env)
    assert (retry.returncode, retry.stdout, retry.stderr) == (0, b"applied 2\n", b""), retry
    assert read(working) == (
        [*before_rows, (2, "first append"), (3, "second append")],
        [*before_ledger, (2, digest(good_sql))],
    )
    assert source.read_bytes() == source_bytes
    assert read(source) == (before_rows, before_ledger)
    assert (first.read_bytes(), malformed.read_bytes(), cleaned.read_bytes()) == (FIRST, bad_sql, good_sql)
    assert not any(Path(str(source) + suffix).exists() for suffix in ("-journal", "-wal", "-shm"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-nul-migration-") as directory:
        verify(Path(directory))
    print("SQLite SQL-file rejection leaves no migration receipt or partial writes; clean retry and independent readback passed")
