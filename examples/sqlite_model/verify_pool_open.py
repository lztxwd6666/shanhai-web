"""Verify writable SQLite initialization and pool retry against one owned reader."""
from contextlib import closing
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from dev_process import build_executable
from moon_env import moon_environment
from new import checkout_metadata, tasks_manifest, tasks_workspace_manifest


def seed(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT NOT NULL) STRICT")
        db.execute("INSERT INTO notes VALUES (1, 'existing')")
        assert db.execute("PRAGMA main.journal_mode").fetchone() == ("delete",)


def build(root):
    project = root / "pool_open"
    project.mkdir()
    target = root / "build"
    (project / "moon.mod").write_text(
        tasks_manifest(project.name, checkout_metadata(ROOT)["version"]), encoding="utf-8",
    )
    (project / "moon.work").write_text(tasks_workspace_manifest(project), encoding="utf-8")
    (project / "moon.pkg").write_text('''supported_targets = "-all+native"
import {
  "moonbitlang/core/async",
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
  "lztxwd6666/shanhai-web/db",
}
pkgtype(kind: "executable")
''', encoding="utf-8")
    shutil.copyfile(Path(__file__).with_name("pool_open_runner.mbt.in"), project / "main.mbt")
    result = subprocess.run(
        ["moon", "build", ".", "--target", "native", "--frozen", "--deny-warn",
         "--output-json", "--target-dir", target],
        cwd=project, env=moon_environment(), capture_output=True, check=True, timeout=60,
    )
    return build_executable(result.stdout, target, "local/pool_open", package=".")


def held_reader(root, binary, working):
    report = root / "attempt.txt"
    ready = root / "attempt-ready"
    release = root / "reader-released"
    with closing(sqlite3.connect(working)) as db:
        db.execute("BEGIN")
        assert db.execute("SELECT title FROM notes WHERE id=1").fetchall() == [("existing",)]
        with subprocess.Popen(
            [binary, working, report, ready, release],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            try:
                deadline = time.monotonic() + 15
                while not ready.exists():
                    if process.poll() is not None or time.monotonic() > deadline:
                        raise RuntimeError("native fixture did not report the held-reader attempt")
                    time.sleep(0.02)
                attempt = report.read_text(encoding="utf-8").splitlines()
                assert db.execute("SELECT title FROM notes WHERE id=1").fetchall() == [("existing",)]
                assert db.execute("PRAGMA main.journal_mode").fetchone() == ("delete",)
                db.rollback()
                release.touch()
                stdout, stderr = process.communicate(timeout=10)
                assert process.returncode == 0, (attempt, stdout, stderr)
                assert attempt[0].startswith("open:") and "WAL" in attempt[0], attempt
                assert attempt[1].startswith("open:") and "WAL" in attempt[1], attempt
                assert attempt[2:] == ["0", "0"], attempt
                assert stdout == "pool retry committed on initialized WAL session\n" and not stderr
                print("held reader:", attempt[:2], "live/idle:", attempt[2:])
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.communicate(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.communicate(timeout=2)


def verify(root):
    source = root / "source.sqlite3"
    seed(source)
    original = source.read_bytes()
    working = root / "working.sqlite3"
    shutil.copyfile(source, working)
    held_reader(root, build(root), working)
    with closing(sqlite3.connect(working.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT id,title FROM notes ORDER BY id").fetchall() == [
            (1, "existing"), (2, "after release"),
        ]
        assert db.execute("PRAGMA main.journal_mode").fetchone() == ("wal",)
    assert source.read_bytes() == original
    assert not any(Path(str(source) + suffix).exists() for suffix in ("-journal", "-wal", "-shm"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-pool-open-") as directory:
        verify(Path(directory))
    print("Owned reader blocked writable WAL initialization without creating a loan; same-pool retry and independent SQLite readback passed")
