"""Rehearse and compile a model for a STRICT table with leading underscores."""

from contextlib import closing
import hashlib
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

from verify_copy import assert_unchanged, migrate, write_sql
from verify_schema_diff import run, ROOT

sys.path.insert(0, str(ROOT / "scripts"))
from moon_env import moon_environment
from new import checkout_metadata, tasks_manifest, tasks_workspace_manifest

BASE = b"CREATE TABLE _notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT;\n"
ADDITION = b'ALTER TABLE main."_notes" ADD COLUMN "_revision" INTEGER NOT NULL DEFAULT 0;\n'


def snapshots(root):
    source, desired = root / "before.sqlite3", root / "desired.sqlite3"
    with closing(sqlite3.connect(source)) as db, db:
        db.execute(BASE.decode())
        db.execute("INSERT INTO _notes VALUES (7, 'existing')")
        db.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, "
                   "name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        db.execute("INSERT INTO schema_migrations VALUES (2, 'Create notes', ?, 0)",
                   (hashlib.sha256(BASE).hexdigest(),))
    shutil.copyfile(source, desired)
    with closing(sqlite3.connect(desired)) as db, db:
        db.execute(ADDITION.decode())
    return source, desired


def export(root, database, model):
    assert run(root, "generate", "--sqlite", str(database), "--table", "_notes",
               "--name", "UnderNote", "--output", str(model)) == b""
    return model.read_bytes()


def verify_model(root, model, database):
    project = model.parent
    (project / "moon.mod").write_text(tasks_manifest(project.name, checkout_metadata(ROOT)["version"]))
    (project / "moon.work").write_text(tasks_workspace_manifest(project))
    (project / "moon.pkg").write_text('''supported_targets = "-all+native"
import {
  "moonbitlang/core/env",
  "lztxwd6666/shanhai-web/db",
}
pkgtype(kind: "executable")
''')
    shutil.copyfile(Path(__file__).with_name("underscore_model_runner.mbt.in"), project / "main.mbt")
    result = subprocess.run(
        ["moon", "run", ".", "--target", "native", "--frozen", "--deny-warn",
         "--target-dir", str(root / "target"), "--", str(database)],
        cwd=project, env=moon_environment(), capture_output=True, text=True, timeout=60,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout == "generated underscore model read and updated the reviewed row\n"


def catalog_and_rows(database):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
        return (
            db.execute("SELECT type, name, tbl_name, sql FROM main.sqlite_schema ORDER BY type,name").fetchall(),
            db.execute("SELECT * FROM _notes ORDER BY id").fetchall(),
        )


def verify(root):
    source, desired = snapshots(root)
    original = source.read_bytes(), desired.read_bytes()
    old_model = root / "old.mbt"
    project = root / "under_model"
    project.mkdir()
    new_model = project / "note.mbt"
    assert b"field__revision" not in export(root, source, old_model)
    generated = export(root, desired, new_model)
    assert b'field__revision : Int64' in generated
    assert b'name="main._notes"' in generated or b'name = "main._notes"' in generated

    emitted = run(root, "schema-diff", "--from", source.name, "--to", desired.name, "--table", "_notes")
    assert emitted == ADDITION
    steps = ("--step", "2", "Create notes", write_sql(root, "002.sql", BASE),
             "--step", "5", "Add revision", write_sql(root, "005.sql", emitted))
    reviewed = root / "reviewed.sqlite3"
    schema = ("--expect-schema", str(desired))
    review = migrate(source, steps, "--review-copy", str(reviewed), *schema)
    assert review["pending"] == [{"version": "5", "name": "Add revision"}] and not reviewed.exists()
    applied = migrate(source, steps, "--apply-copy", str(reviewed),
                      "--approve-review", review["review_sha256"], *schema)
    assert applied["applied"] == review["pending"] and applied["schema_matches"]
    assert catalog_and_rows(reviewed) == catalog_and_rows(desired)
    assert run(root, "generate", "--sqlite", str(reviewed), "--table", "_notes",
               "--name", "UnderNote", "--check", str(new_model)) == b""
    verify_model(root, new_model, reviewed)
    with closing(sqlite3.connect(reviewed.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT * FROM _notes").fetchall() == [(7, "existing", 4)]
        assert db.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall() == [
            (2, hashlib.sha256(BASE).hexdigest()), (5, hashlib.sha256(ADDITION).hexdigest()),
        ]
        assert db.execute("PRAGMA quick_check(1)").fetchall() == [("ok",)]
    assert new_model.read_bytes() == generated
    for path, before in zip((source, desired), original, strict=True):
        assert_unchanged(path, before)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-underscore-diff-") as directory:
        verify(Path(directory))
    print("Leading-underscore schema diff, reviewed migration, regenerated model and independent SQLite readback verified")
