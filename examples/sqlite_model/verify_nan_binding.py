"""Generate a nullable REAL model and verify its transaction on a disposable file."""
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


def seed(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("CREATE TABLE readings (id INTEGER PRIMARY KEY, reading REAL) STRICT")
        db.execute("INSERT INTO readings VALUES (1, 1.5)")


def read(path):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        return db.execute("SELECT id, reading, typeof(reading) FROM readings ORDER BY id").fetchall()


def generate(project, source):
    project.mkdir()
    (project / "moon.mod").write_text(
        tasks_manifest(project.name, checkout_metadata(ROOT)["version"]), encoding="utf-8",
    )
    (project / "moon.work").write_text(tasks_workspace_manifest(project), encoding="utf-8")
    (project / "moon.pkg").write_text('''supported_targets = "-all+native"

import {
  "lztxwd6666/shanhai-web/db",
}

import {
  "moonbitlang/core/env",
} for "test"
''', encoding="utf-8")
    model = project / "reading.mbt"
    generated = subprocess.run(
        [sys.executable, "-B", ROOT / "scripts/shanhai.py", "generate",
         "--sqlite", source, "--table", "readings", "--name", "Reading", "--output", model],
        capture_output=True, timeout=50,
    )
    assert (generated.returncode, generated.stdout, generated.stderr) == (0, b"", b""), generated
    assert b"field_reading : Double?" in model.read_bytes()
    shutil.copyfile(Path(__file__).with_name("nan_reading_test.mbt.in"), project / "reading_test.mbt")


def verify(root):
    source = root / "original.sqlite3"
    seed(source)
    original = source.read_bytes()
    working = root / "working.sqlite3"
    shutil.copyfile(source, working)
    project = root / "nan_reading"
    generate(project, source)
    result = subprocess.run(
        ["moon", "test", ".", "--target", "native", "--frozen", "--deny-warn"],
        cwd=project, env=dict(moon_environment(), SHANHAI_SQLITE_MODEL_FIXTURE=str(working)),
        capture_output=True, text=True, timeout=50,
    )
    observed = read(working)
    assert result.returncode == 0, (result.stdout, result.stderr, observed)
    assert "Total tests: 1, passed: 1, failed: 0." in result.stdout
    assert observed == [
        (1, 1.5, "real"), (4, None, "null"), (5, 2.5, "real"),
        (6, float("inf"), "real"), (7, float("-inf"), "real"),
    ], observed
    assert source.read_bytes() == original and read(source) == [(1, 1.5, "real")]
    assert not any(Path(str(source) + suffix).exists() for suffix in ("-journal", "-wal", "-shm"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-nan-binding-") as directory:
        verify(Path(directory))
    print("Generated nullable REAL: NaN transaction rejected; explicit NULL, finite and infinite values independently verified")
