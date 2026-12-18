"""Run against a disposable source copy and a Python-created SQLite file."""

import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-model-") as temp:
        path = Path(temp) / "notes.sqlite3"
        with sqlite3.connect(path) as conn:
            conn.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL DEFAULT 'draft', payload BLOB) STRICT")
            conn.execute("INSERT INTO notes(body) VALUES (?)", ("from python",))
        conn.close()
        original = path.read_bytes()
        copy = Path(temp) / "source"
        shutil.copytree(root, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        env = dict(os.environ, SHANHAI_SQLITE_MODEL_FIXTURE=str(path))
        generated = subprocess.check_output(
            ["moon", "run", "examples/sqlite_model/generate", "--target", "native", "--frozen", "--deny-warn"],
            cwd=copy, env=env,
        )
        if path.read_bytes() != original:
            raise RuntimeError("generation changed the SQLite fixture")
        (copy / "examples/sqlite_model/note.mbt").write_bytes(generated)
        subprocess.run(
            ["moon", "test", "examples/sqlite_model/note_test.mbt", "--target",
             "native", "--frozen", "--deny-warn", "-F", "*external disposable fixture*"],
            cwd=copy, env=env, check=True,
        )
        with sqlite3.connect(path) as conn:
            rows = conn.execute("SELECT id, body, payload FROM notes ORDER BY id").fetchall()
        conn.close()
        if rows != [(1, "from python", None), (2, "from moonbit", b"\x00\xff")]:
            raise RuntimeError(f"unexpected persisted rows: {rows!r}")
        print("SQLite file unchanged by generation; fresh model and independent readback passed")


if __name__ == "__main__":
    main()
