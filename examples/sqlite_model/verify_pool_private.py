"""Verify anonymous SQLite pools and two ordinary named-file pool loans."""

from contextlib import closing
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from moon_env import moon_environment
from new import checkout_metadata, tasks_manifest, tasks_workspace_manifest


def verify(root):
    # SQLite itself gives a private temporary database to each empty path.
    with closing(sqlite3.connect("")) as first, closing(sqlite3.connect("")) as second:
        with first:
            first.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
            first.execute("INSERT INTO notes VALUES (7)")
        assert first.execute("SELECT id FROM notes").fetchall() == [(7,)]
        assert not second.execute("SELECT name FROM sqlite_schema WHERE name='notes'").fetchall()

    source = root / "source.sqlite3"
    working = root / "working.sqlite3"
    with closing(sqlite3.connect(source)) as db, db:
        db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY) STRICT")
        db.execute("INSERT INTO notes VALUES (1)")
    original = source.read_bytes()
    shutil.copyfile(source, working)

    project = root / "pool_private"
    project.mkdir()
    (project / "moon.mod").write_text(tasks_manifest(project.name, checkout_metadata(ROOT)["version"]))
    (project / "moon.work").write_text(tasks_workspace_manifest(project))
    (project / "moon.pkg").write_text('''supported_targets = "-all+native"
import {
  "moonbitlang/core/env",
  "lztxwd6666/shanhai-web/db",
}
pkgtype(kind: "executable")
''')
    shutil.copyfile(Path(__file__).with_name("pool_private_runner.mbt.in"), project / "main.mbt")
    result = subprocess.run(
        ["moon", "run", ".", "--target", "native", "--frozen", "--deny-warn",
         "--target-dir", str(root / "target"), "--", str(working)],
        cwd=project, env=moon_environment(), capture_output=True, text=True, timeout=60,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout == "private pools retain one database; named pool shares committed rows\n"
    with closing(sqlite3.connect(working.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT id FROM notes ORDER BY id").fetchall() == [(1,), (2,), (3,)]
        assert db.execute("PRAGMA main.journal_mode").fetchone() == ("wal",)
        assert db.execute("PRAGMA quick_check(1)").fetchall() == [("ok",)]
    assert source.read_bytes() == original
    assert not any(Path(str(source) + suffix).exists() for suffix in ("-journal", "-wal", "-shm"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-private-pools-") as directory:
        verify(Path(directory))
    print("Anonymous temporary pool preserves its database, named-file pool retains capacity and persisted rows")
