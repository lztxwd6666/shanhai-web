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
NULLABLE = b'ALTER TABLE main."products" ADD COLUMN subtitle TEXT;\n'
REQUIRED = b'ALTER TABLE main."products" ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;\n'


def query(db, sql):
    return db.execute(sql).fetchall()


def run(work, *args):
    return subprocess.check_output(
        [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"), *args],
        cwd=work, timeout=85,
    )


def snapshots(work, expected_sql):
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
        db.execute(expected_sql.decode("ascii"))
    return baseline, target


def verify_db(destination, target, expected_sql):
    initial, updated = (0, 3) if expected_sql == REQUIRED else (None, "winter")
    schema = "SELECT type, name, sql FROM sqlite_schema ORDER BY type, name"
    with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as desired:
        expected = query(desired, schema)
    with closing(sqlite3.connect(destination)) as db, db:
        assert query(db, schema) == expected
        assert query(db, "SELECT * FROM products ORDER BY id") == [(7, "tea", initial), (8, "coffee", initial)]
        assert query(db, "SELECT version,checksum FROM schema_migrations ORDER BY version") == [
            (2, hashlib.sha256(BASE).hexdigest()), (5, hashlib.sha256(expected_sql).hexdigest()),
        ]
        db.execute("INSERT INTO products(id,title) VALUES(9, 'cocoa')")
        db.execute("INSERT INTO products VALUES(10, 'soda', ?)", (updated,))
    with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
        assert query(db, "SELECT * FROM products ORDER BY id") == [
            (7, "tea", initial), (8, "coffee", initial), (9, "cocoa", initial), (10, "soda", updated),
        ]


def verify_preview(expected_sql, label):
    with tempfile.TemporaryDirectory(prefix="shanhai-schema-diff-proof-") as temporary:
        work = Path(temporary)
        baseline, target = snapshots(work, expected_sql)
        original = baseline.read_bytes(), target.read_bytes()
        observed = run(work, "schema-diff", "--from", baseline.name, "--to", target.name, "--table", "products")
        assert observed == expected_sql
        (work / "002.sql").write_bytes(BASE)
        (work / "005.sql").write_bytes(observed)
        (work / "plan.json").write_text(json.dumps({
            "schema_version": 1, "steps": [["2", "Create products", "002.sql"], ["5", label, "005.sql"]],
        }), encoding="utf-8")
        destination = work / "reviewed.sqlite3"
        command = ("migrate", "--sqlite", baseline.name, "--plan", "plan.json")
        review = json.loads(run(work, *command, "--review-copy", destination.name))
        pending = [{"version": "5", "name": label}]
        assert review["pending"] == pending and not destination.exists()
        result = json.loads(run(work, *command, "--apply-copy", destination.name,
                                "--approve-review", review["review_sha256"]))
        assert result["applied"] == pending
        verify_db(destination, target, expected_sql)
        assert original == (baseline.read_bytes(), target.read_bytes())
        assert not list(work.glob("*.sqlite3-*"))
        print(f"verified SQLite schema diff and reviewed copy: {label}")


def verify_collation_ownership():
    """Matching xinfo cannot distinguish which column owns a COLLATE clause."""
    with tempfile.TemporaryDirectory(prefix="shanhai-schema-collation-") as temporary:
        work = Path(temporary)
        base, desired, moved, replay = (work / name for name in (
            "base.sqlite3", "desired.sqlite3", "moved.sqlite3", "replay.sqlite3",
        ))
        for path, columns in (
            (base, "title TEXT COLLATE NOCASE"),
            (desired, "title TEXT COLLATE NOCASE, subtitle TEXT"),
            (moved, "title TEXT, subtitle TEXT COLLATE NOCASE"),
        ):
            with closing(sqlite3.connect(path)) as db, db:
                db.execute(f"CREATE TABLE products (id INTEGER PRIMARY KEY, {columns}) STRICT")
                db.execute("INSERT INTO products(id,title) VALUES(7, ?)", ("TEA",))
                if path != base:
                    db.execute("UPDATE products SET subtitle = ?", ("TEA",))

        def readback(path):
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
                return (
                    query(db, "PRAGMA main.table_xinfo(products)"),
                    query(db, "SELECT sql FROM main.sqlite_schema WHERE name='products'"),
                    db.execute("SELECT title = ?, subtitle = ? FROM products",
                               ("tea", "tea")).fetchall(),
                )

        original = [path.read_bytes() for path in (base, desired, moved)]
        command = ("schema-diff", "--from", base.name, "--table", "products", "--to")
        expected, drift = readback(desired), readback(moved)
        assert expected[0] == drift[0] and expected[2] == [(1, 0)] and drift[2] == [(0, 1)]
        emitted = run(work, *command, desired.name)
        assert emitted == NULLABLE
        shutil.copyfile(base, replay)
        with closing(sqlite3.connect(replay)) as db, db:
            db.execute(emitted.decode("ascii"))
            db.execute("UPDATE products SET subtitle = ?", ("TEA",))
        assert readback(replay) == expected
        refused = subprocess.run(
            [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"), *command, moved.name],
            cwd=work, capture_output=True, timeout=15,
        )
        assert refused.returncode == 1 and not refused.stdout, (
            f"schema-diff emitted SQL for different comparison semantics: {refused.stdout!r}"
        )
        assert b"exact SQLite ALTER addition" in refused.stderr, refused.stderr
        assert original == [path.read_bytes() for path in (base, desired, moved)]
        assert not list(work.glob("*.sqlite3-*"))
        print("verified exact SQLite ALTER preserves column collations; moved COLLATE refused")


if __name__ == "__main__":
    verify_collation_ownership()
    verify_preview(NULLABLE, "Add subtitle")
    verify_preview(REQUIRED, "Add attempts with an integer default")
