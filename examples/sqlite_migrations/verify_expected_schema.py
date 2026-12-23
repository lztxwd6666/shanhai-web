"""Verify review/apply accepts the exact desired schema, not desired row data."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import tempfile

from verify_schema_diff import run

BASE = b"CREATE TABLE products (id INTEGER PRIMARY KEY, title TEXT NOT NULL) STRICT;\n"
STEP = b"ALTER TABLE products ADD COLUMN subtitle TEXT;\nCREATE INDEX subtitle_index ON products(subtitle);\n"


def make_snapshots(work):
    baseline, desired = work / "base.sqlite3", work / "desired.sqlite3"
    with closing(sqlite3.connect(baseline)) as db, db:
        db.execute(BASE.decode())
        db.execute("INSERT INTO products VALUES(7, 'tea'), (8, 'coffee')")
        db.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY,"
                   " name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        db.execute("INSERT INTO schema_migrations VALUES(2, 'Create products', ?, 0)",
                   (hashlib.sha256(BASE).hexdigest(),))
    shutil.copyfile(baseline, desired)
    with closing(sqlite3.connect(desired)) as db, db:
        db.executescript(STEP.decode())
        db.execute("UPDATE products SET subtitle='target-only' WHERE id=7")
    return baseline, desired


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-expected-schema-") as temporary:
        work = Path(temporary)
        baseline, desired = make_snapshots(work)
        originals = baseline.read_bytes(), desired.read_bytes()
        (work / "002.sql").write_bytes(BASE)
        (work / "005.sql").write_bytes(STEP)
        (work / "plan.json").write_text(json.dumps({
            "schema_version": 1,
            "steps": [["2", "Create products", "002.sql"], ["5", "Add subtitles", "005.sql"]],
        }), encoding="utf-8")
        destination = work / "reviewed.sqlite3"
        command = ("migrate", "--sqlite", baseline.name, "--plan", "plan.json")
        ordinary = json.loads(run(work, *command, "--review-copy", destination.name))
        assert "expected_schema" not in ordinary
        expect = ("--expect-schema", desired.name)
        review = json.loads(run(work, *command, "--review-copy", destination.name, *expect))
        assert review["review_sha256"] != ordinary["review_sha256"]
        assert review["expected_schema"] == str(desired)
        pending = [{"version": "5", "name": "Add subtitles"}]
        assert review["pending"] == pending and not destination.exists()
        result = json.loads(run(work, *command, "--apply-copy", destination.name,
                                "--approve-review", review["review_sha256"], *expect))
        assert result["schema_matches"] and result["applied"] == pending
        schema = "SELECT type, name, tbl_name, sql FROM sqlite_schema ORDER BY type, name"
        with closing(sqlite3.connect(desired.as_uri() + "?mode=ro", uri=True)) as db:
            expected_catalog = db.execute(schema).fetchall()
        with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute(schema).fetchall() == expected_catalog
            assert db.execute("SELECT * FROM products ORDER BY id").fetchall() == [
                (7, "tea", None), (8, "coffee", None),
            ]
            assert db.execute("SELECT version,checksum FROM schema_migrations ORDER BY version").fetchall() == [
                (2, hashlib.sha256(BASE).hexdigest()), (5, hashlib.sha256(STEP).hexdigest()),
            ]
        assert originals == (baseline.read_bytes(), desired.read_bytes())
        assert not list(work.glob("*.sqlite3-*"))
        print("verified digest-bound SQLite schema acceptance on a new copy with exact catalog and retained data")


if __name__ == "__main__":
    main()
