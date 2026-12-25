"""Generate a typed model for an independent legacy TEXT fixture."""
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

ROWS = [
    (1, "text", "76616C6964", "blob", "00FF"),
    (2, "text", "61FF62", "blob", "00FF"),
]


def seed(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, "
                   "body TEXT NOT NULL DEFAULT (CAST(X'61FF62' AS TEXT)), "
                   "payload BLOB NOT NULL DEFAULT X'00FF') STRICT")
        db.execute("INSERT INTO notes(id,body) VALUES(1,'valid')")
        db.execute("INSERT INTO notes(id) VALUES(2)")


def read(path):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("PRAGMA quick_check(1)").fetchone() == ("ok",)
        # Inspect exact storage bytes independently, not a lossy text decoder.
        return db.execute(
            "SELECT id, typeof(body), hex(CAST(body AS BLOB)), typeof(payload), "
            "hex(payload) FROM notes ORDER BY id"
        ).fetchall()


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
    model = project / "note.mbt"
    result = subprocess.run(
        [sys.executable, "-B", ROOT / "scripts/shanhai.py", "generate", "--sqlite", source,
         "--table", "notes", "--name", "LegacyNote", "--output", model],
        capture_output=True, timeout=50,
    )
    assert (result.returncode, result.stdout, result.stderr) == (0, b"", b""), result
    assert b"field_body : String" in model.read_bytes() and b"field_payload : Bytes" in model.read_bytes()
    shutil.copyfile(Path(__file__).with_name("legacy_text_test.mbt.in"), project / "note_test.mbt")


def verify(root):
    source = root / "original.sqlite3"
    seed(source)
    original = source.read_bytes()
    assert read(source) == ROWS
    working = root / "working.sqlite3"
    shutil.copyfile(source, working)
    project = root / "typed_text"
    generate(project, source)
    result = subprocess.run(
        ["moon", "test", ".", "--target", "native", "--frozen", "--deny-warn"],
        cwd=project, env=dict(moon_environment(), SHANHAI_SQLITE_MODEL_FIXTURE=str(working)),
        capture_output=True, text=True, timeout=50,
    )
    observed = read(working)
    assert result.returncode == 0, (result.stdout, result.stderr, observed)
    assert "Total tests: 1, passed: 1, failed: 0." in result.stdout
    assert observed == [*ROWS, (4, "text", "正常\0".encode().hex().upper(), "blob", "00FF")], observed
    assert source.read_bytes() == original and read(source) == ROWS
    assert not any(Path(str(source) + suffix).exists() for suffix in ("-journal", "-wal", "-shm"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-legacy-text-") as directory:
        verify(Path(directory))
    print("Generated legacy TEXT model rejects malformed bytes; typed RETURNING writes rolled back and valid text/blob independently verified")
