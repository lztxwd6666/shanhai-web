"""Compile the CLI-exported model against a Python-created disposable SQLite file."""

import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def main():
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-model-") as temp:
        path = Path(temp) / "notes.sqlite3"
        with sqlite3.connect(path) as conn:
            conn.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL DEFAULT 'draft', payload BLOB DEFAULT X'') STRICT")
            conn.execute("INSERT INTO notes(body) VALUES (?)", ("from python",))
        conn.close()
        original = path.read_bytes()
        copy = Path(temp) / "source"
        shutil.copytree(root, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        env = dict(os.environ, SHANHAI_SQLITE_MODEL_FIXTURE=str(path))
        command = [
            sys.executable, "-B", "scripts/shanhai.py", "generate", "--sqlite", str(path),
            "--table", "notes", "--name", "Note",
        ]
        output = copy / "examples/sqlite_model/note.mbt"
        previous_source = output.read_bytes()
        refused = subprocess.run(
            [*command, "--output", str(output)], cwd=copy, env=env,
            capture_output=True, timeout=5,
        )
        if refused.returncode != 1 or refused.stdout or b"refusing to overwrite" not in refused.stderr:
            raise RuntimeError("generation did not refuse the existing source file")
        if output.read_bytes() != previous_source:
            raise RuntimeError("generation changed the existing source file")
        generated = subprocess.check_output(command, cwd=copy, env=env, timeout=50)
        if not generated.startswith(b"///|\npub(all) struct Note {\n"):
            raise RuntimeError("preview did not emit the requested MoonBit record")
        if b'name="main.notes"' not in generated:
            raise RuntimeError("generated model did not retain the inspected main schema")
        # Replace only the bundled fixture in the disposable source checkout.
        output.unlink()
        exported = subprocess.run(
            [*command, "--output", str(output)], cwd=copy, env=env,
            capture_output=True, check=True, timeout=50,
        )
        if exported.stdout or output.read_bytes() != generated:
            raise RuntimeError("file export must be silent and match preview bytes")
        if path.read_bytes() != original or any(
            Path(str(path) + ending).exists() for ending in ("-wal", "-shm", "-journal")
        ):
            raise RuntimeError("generation changed the SQLite fixture or added a sidecar")
        subprocess.run(
            ["moon", "test", "examples/sqlite_model/note_test.mbt", "--target",
             "native", "--frozen", "--deny-warn", "-F", "*external disposable fixture*"],
            cwd=copy, env=env, check=True,
        )
        with sqlite3.connect(path) as conn:
            rows = conn.execute("SELECT id, body, payload FROM notes ORDER BY id").fetchall()
        conn.close()
        if rows != [
            (1, "from python", b""),
            (2, "from moonbit", b"\x00\xff"),
            (3, "draft", b""),
            (4, "explicit null", None),
            (5, "explicit empty", b""),
        ]:
            raise RuntimeError(f"unexpected persisted rows: {rows!r}")
        print("CLI export matched preview and compiled unchanged; independent SQLite readback passed")


if __name__ == "__main__":
    main()
