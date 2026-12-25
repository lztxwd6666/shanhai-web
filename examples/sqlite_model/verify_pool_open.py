"""Verify writable SQLite initialization and pool retry on disposable files."""
from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from dev_process import build_executable
from moon_env import moon_environment
from new import checkout_metadata, tasks_manifest, tasks_workspace_manifest


def seed(path, mode):
    with closing(sqlite3.connect(path)) as db, db:
        sql = "PRAGMA main.journal_mode=WAL" if mode == "wal" else "PRAGMA main.journal_mode=DELETE"
        assert db.execute(sql).fetchone() == (mode,)
        db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT NOT NULL) STRICT")
        db.execute("INSERT INTO notes VALUES (1, 'existing')")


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


def opening_attempt(root, binary, working, mode, diagnostic, recover):
    report = root / "attempt.txt"
    ready = root / "attempt-ready"
    release = root / "writable-restored"
    with subprocess.Popen(
        [binary, working, report, ready, release, mode],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as process:
        try:
            deadline = time.monotonic() + 15
            while not ready.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("native fixture did not report the blocked attempt")
                time.sleep(0.02)
            attempt = report.read_text(encoding="utf-8").splitlines()
            recover()
            release.touch()
            stdout, stderr = process.communicate(timeout=10)
            assert process.returncode == 0, (attempt, stdout, stderr)
            assert all(item.startswith("open:") and diagnostic in item for item in attempt[:2]), attempt
            assert attempt[2:] == ["0", "0"], attempt
            assert stdout == "pool retry committed on initialized WAL session\n" and not stderr
            print("blocked writable open:", attempt[:2], "live/idle:", attempt[2:])
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.communicate(timeout=2)


def held_reader(root, binary, working):
    with closing(sqlite3.connect(working)) as db:
        db.execute("BEGIN")
        assert db.execute("SELECT title FROM notes WHERE id=1").fetchall() == [("existing",)]

        def recover():
            assert db.execute("SELECT title FROM notes WHERE id=1").fetchall() == [("existing",)]
            assert db.execute("PRAGMA main.journal_mode").fetchone() == ("delete",)
            db.rollback()

        opening_attempt(root, binary, working, "delete", "WAL", recover)


def readonly_file(root, binary, working):
    working.chmod(0o400)
    try:
        assert not os.access(working, os.W_OK), "run the permission fixture as a nonprivileged file owner"

        def recover():
            with closing(sqlite3.connect(working.as_uri() + "?mode=ro", uri=True)) as db:
                assert db.execute("SELECT title FROM notes WHERE id=1").fetchall() == [("existing",)]
                assert db.execute("PRAGMA main.journal_mode").fetchone() == ("wal",)
            working.chmod(0o600)
            # SQLite can create the WAL shared-memory sidecar using the
            # read-only main file's permissions. Restore only the regular,
            # owner-owned sidecars in this private fixture as well.
            for suffix in ("-wal", "-shm"):
                sidecar = working.with_name(working.name + suffix)
                if sidecar.exists():
                    info = sidecar.lstat()
                    assert stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    before = stat.S_IMODE(info.st_mode)
                    sidecar.chmod(before | stat.S_IWUSR)
                    after = stat.S_IMODE(sidecar.stat().st_mode)
                    assert after == (before | stat.S_IWUSR)
                    print(f"fixture sidecar {suffix}: {before:#o} -> {after:#o}")

        opening_attempt(root, binary, working, "wal", "read-only", recover)
    finally:
        working.chmod(0o600)


def verify(root):
    binary = build(root)
    for mode, scenario in (("delete", held_reader), ("wal", readonly_file)):
        area = root / mode
        area.mkdir()
        source = area / "source.sqlite3"
        seed(source, mode)
        original = source.read_bytes()
        working = area / "working.sqlite3"
        shutil.copyfile(source, working)
        scenario(area, binary, working)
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
    print("Reader-blocked WAL and read-only file refused without a loan; same-pool retries and independent SQLite readback passed")
