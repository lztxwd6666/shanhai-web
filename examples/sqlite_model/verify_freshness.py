"""Rehearse a schema change and check generated models against both snapshots."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
INITIAL = b"CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT;\n"
ADD_PRIORITY = b"ALTER TABLE notes ADD COLUMN priority INTEGER NOT NULL DEFAULT 0;\n"


def seed(path):
    with closing(sqlite3.connect(path)) as conn:
        conn.executescript(INITIAL.decode("ascii"))
        with conn:
            conn.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, "
                         "name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
            conn.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)",
                         (1, "Create notes", hashlib.sha256(INITIAL).hexdigest(), 0))
            conn.execute("INSERT INTO notes(id, body) VALUES (?, ?)", (1, "from python"))


def command(tool, database, *options, status=0):
    result = subprocess.run(
        [sys.executable, "-B", "scripts/shanhai.py", tool, "--sqlite", str(database), *options],
        cwd=ROOT, capture_output=True, timeout=85,
    )
    if result.returncode != status:
        raise RuntimeError(f"{tool} exited {result.returncode}, expected {status}: {result.stderr!r}")
    return result


def export(database, path):
    command("generate", database, "--table", "notes", "--name", "Note", "--output", str(path))
    model = path.read_bytes()
    if b"pub(all) struct Note {\n" not in model:
        raise RuntimeError("expected the generated Note model")
    return model


def check(database, path, status):
    original = {file: file.read_bytes() for file in (database, path)}
    result = command("generate", database, "--table", "notes", "--name", "Note",
                     "--check", str(path), status=status)
    if result.stdout or (status == 0 and result.stderr):
        raise RuntimeError("freshness check should not emit model contents or log successful checks")
    if status == 3 and b"model differs" not in result.stderr:
        raise RuntimeError("freshness check did not distinguish model drift")
    for file, before in original.items():
        if file.read_bytes() != before:
            raise RuntimeError(f"freshness check modified {file.name}")
    if any(Path(str(database) + suffix).exists() for suffix in ("-journal", "-wal", "-shm")):
        raise RuntimeError("freshness check created a SQLite sidecar")


def format_project(source):
    """Format the generated package just as a developer would."""
    project = source.parent
    (project / "moon.mod").write_text(
        'name = "local/model-fixture"\n\nversion = "0.1.0"\n', encoding="utf-8",
    )
    (project / "moon.pkg").touch()
    subprocess.run(["moon", "fmt", str(source)], cwd=project, check=True, timeout=25)


def rehearse(original, migrated, first, next_step):
    steps = ("--step", "1", "Create notes", str(first),
             "--step", "5", "Add priority", str(next_step))
    review = json.loads(command("migrate", original, *steps, "--review-copy", str(migrated)).stdout)
    if review["pending"] != [{"version": "5", "name": "Add priority"}]:
        raise RuntimeError("expected a single pending migration")
    applied = json.loads(command(
        "migrate", original, *steps, "--apply-copy", str(migrated),
        "--approve-review", review["review_sha256"],
    ).stdout)
    if applied["applied"] != review["pending"]:
        raise RuntimeError("unexpected reviewed SQLite migration results")


def inspect(path, columns, versions):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as conn:
        found_columns = conn.execute("PRAGMA table_info(notes)").fetchall()
        ledger = conn.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall()
        rows = conn.execute("SELECT id, body FROM notes").fetchall()
    if [column[1] for column in found_columns] != columns or rows != [(1, "from python")]:
        raise RuntimeError("independent SQLite schema or data did not match")
    if ledger != [(version, hashlib.sha256(sql).hexdigest()) for version, sql in versions]:
        raise RuntimeError("independent SQLite ledger did not match")


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-model-freshness-") as temporary:
        root = Path(temporary)
        original = root / "original schema.sqlite3"
        migrated = root / "reviewed newer schema.sqlite3"
        first = root / "01 notes.sql"
        next_step = root / "05 priority.sql"
        model_package = root / "formatted package"
        model_package.mkdir()
        old_model = model_package / "note.mbt"
        new_model = root / "regenerated model.mbt"
        first.write_bytes(INITIAL)
        next_step.write_bytes(ADD_PRIORITY)
        seed(original)
        original_database = original.read_bytes()
        original_model = export(original, old_model)
        format_project(old_model)
        check(original, old_model, 0)
        if old_model.read_bytes() != original_model:
            raise RuntimeError("moon fmt reformatted a freshly exported model")

        rehearse(original, migrated, first, next_step)
        check(migrated, old_model, 3)
        if original.read_bytes() != original_database or old_model.read_bytes() != original_model:
            raise RuntimeError("the original snapshot or model changed")
        inspect(original, ["id", "body"], [(1, INITIAL)])
        inspect(migrated, ["id", "body", "priority"], [(1, INITIAL), (5, ADD_PRIORITY)])

        updated = export(migrated, new_model)
        if b"field_priority : Int64" not in updated or updated == original_model:
            raise RuntimeError("the fresh model did not reflect the migrated schema")
        check(migrated, new_model, 0)
        print("SQLite model freshness: match, stale after reviewed copy migration, regenerated match")


if __name__ == "__main__":
    main()
