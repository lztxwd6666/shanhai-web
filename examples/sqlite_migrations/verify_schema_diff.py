"""Turn an additive snapshot diff into one explicitly reviewed migration."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BASE = b"CREATE TABLE products (id INTEGER PRIMARY KEY, title TEXT NOT NULL) STRICT;\n"
ADD = b'ALTER TABLE main."products" ADD COLUMN subtitle TEXT;\n'


def query(db, sql):
    return db.execute(sql).fetchall()


def run(work, *args):
    return subprocess.check_output(
        [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"), *args],
        cwd=work, timeout=85,
    )


def snapshots(work):
    baseline = work / "base.sqlite3"
    target = work / "target.sqlite3"
    with closing(sqlite3.connect(baseline)) as db, db:
        db.execute(BASE.decode())
        db.execute("INSERT INTO products VALUES(7, 'tea'), (8, 'coffee')")
        db.execute("CREATE INDEX products_title ON products(title)")
        db.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY,"
                   " name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        db.execute("INSERT INTO schema_migrations VALUES(2, 'Create products', ?, 0)",
                   (hashlib.sha256(BASE).hexdigest(),))
    shutil.copyfile(baseline, target)
    with closing(sqlite3.connect(target)) as db, db:
        db.execute("ALTER TABLE products ADD COLUMN subtitle TEXT")
    return baseline, target


def verify_db(destination, target):
    schema = "SELECT type, name, sql FROM sqlite_schema ORDER BY type, name"
    with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as desired:
        expected = query(desired, schema)
    with closing(sqlite3.connect(destination)) as db, db:
        assert query(db, schema) == expected
        assert query(db, "SELECT * FROM products ORDER BY id") == [(7, "tea", None), (8, "coffee", None)]
        assert query(db, "SELECT version,checksum FROM schema_migrations ORDER BY version") == [
            (2, hashlib.sha256(BASE).hexdigest()), (5, hashlib.sha256(ADD).hexdigest()),
        ]
        db.execute("INSERT INTO products VALUES(9, 'cocoa', 'winter')")
    with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
        assert query(db, "SELECT * FROM products ORDER BY id") == [
            (7, "tea", None), (8, "coffee", None), (9, "cocoa", "winter"),
        ]


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-schema-diff-proof-") as temporary:
        work = Path(temporary)
        baseline, target = snapshots(work)
        original = baseline.read_bytes(), target.read_bytes()
        observed = run(work, "schema-diff", "--from", baseline.name, "--to", target.name, "--table", "products")
        assert observed == ADD
        (work / "002.sql").write_bytes(BASE)
        (work / "005.sql").write_bytes(observed)
        (work / "plan.json").write_text(json.dumps({
            "schema_version": 1, "steps": [["2", "Create products", "002.sql"], ["5", "Add subtitle", "005.sql"]],
        }), encoding="utf-8")
        destination = work / "reviewed.sqlite3"
        command = ("migrate", "--sqlite", baseline.name, "--plan", "plan.json")
        review = json.loads(run(work, *command, "--review-copy", destination.name))
        pending = [{"version": "5", "name": "Add subtitle"}]
        assert review["pending"] == pending and not destination.exists()
        result = json.loads(run(work, *command, "--apply-copy", destination.name,
                                "--approve-review", review["review_sha256"]))
        assert result["applied"] == pending
        verify_db(destination, target)
        assert original == (baseline.read_bytes(), target.read_bytes())
        assert not list(work.glob("*.sqlite3-*"))
        print("verified SQLite schema diff, reviewed versioned copy, and exact independent readback")


if __name__ == "__main__":
    main()
