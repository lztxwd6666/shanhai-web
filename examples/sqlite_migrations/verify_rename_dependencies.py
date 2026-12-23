"""Verify a dependent SQLite view and data-audit trigger through copy rehearsal."""

from contextlib import closing
import hashlib
from pathlib import Path
import sqlite3
import tempfile

from verify_copy import apply, assert_unchanged, migrate, review, write_sql

FIRST = b"""CREATE TABLE products(id INTEGER PRIMARY KEY, label TEXT NOT NULL) STRICT;
CREATE TABLE product_audit(product_id INTEGER NOT NULL, display TEXT NOT NULL) STRICT;
CREATE VIEW catalog AS SELECT id, label AS display FROM products;
CREATE TRIGGER product_created AFTER INSERT ON products BEGIN
  INSERT INTO product_audit VALUES (new.id, new.label);
END;
"""
RENAME = b"ALTER TABLE products RENAME COLUMN label TO title;\n"


def initialize(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript(FIRST.decode("ascii"))
        db.execute("INSERT INTO products VALUES (?, ?)", (1, "Oak"))
        db.execute(
            "CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, name TEXT NOT NULL, "
            "checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)"
        )
        db.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)",
                   (1, "Catalog", hashlib.sha256(FIRST).hexdigest(), 0))


def verify_state(path, column, versions):
    before = path.read_bytes()
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as source:
        assert source.execute("SELECT id, display FROM catalog").fetchall() == [(1, "Oak")]
        assert source.execute("SELECT * FROM product_audit").fetchall() == [(1, "Oak")]
        assert [r[1] for r in source.execute("PRAGMA table_info(products)")] == ["id", column]
        assert source.execute(
            "SELECT version,checksum FROM schema_migrations ORDER BY version"
        ).fetchall() == [(version, hashlib.sha256(sql).hexdigest()) for version, sql in versions]
        # Exercise the dependent trigger on a private memory copy, not on the file.
        with closing(sqlite3.connect(":memory:")) as application:
            source.backup(application)
            application.execute("INSERT INTO products VALUES (?, ?)", (2, "Ash"))
            assert application.execute("SELECT display FROM catalog WHERE id=?", (2,)).fetchone() == ("Ash",)
            assert application.execute("SELECT display FROM product_audit WHERE product_id=?", (2,)).fetchone() == ("Ash",)
    assert_unchanged(path, before)


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-rename-dependencies-") as temporary:
        root = Path(temporary)
        source, forward, reversed_copy, replay = [
            root / f"{name}.sqlite3" for name in ("source", "forward", "reversed", "replay")
        ]
        initialize(source)
        baseline = {source: source.read_bytes()}
        plan = ("--step", "1", "Catalog", write_sql(root, "catalog.sql", FIRST),
                "--step", "2", "Rename label", write_sql(root, "rename.sql", RENAME))
        approval = review(source, plan, forward)["review_sha256"]
        apply(source, plan, forward, approval)
        baseline[forward] = forward.read_bytes()
        reverse = ("--reverse-rename", "2", "products", "title", "label")
        approval = migrate(forward, plan, "--review-copy", str(reversed_copy), *reverse)["review_sha256"]
        migrate(forward, plan, "--apply-copy", str(reversed_copy), "--approve-review", approval, *reverse)
        baseline[reversed_copy] = reversed_copy.read_bytes()
        approval = review(reversed_copy, plan, replay)["review_sha256"]
        apply(reversed_copy, plan, replay, approval)

        verify_state(source, "label", [(1, FIRST)])
        verify_state(forward, "title", [(1, FIRST), (2, RENAME)])
        verify_state(reversed_copy, "label", [(1, FIRST)])
        verify_state(replay, "title", [(1, FIRST), (2, RENAME)])
        for path, contents in baseline.items():
            assert_unchanged(path, contents)
    print("SQLite reviewed rename, reversal and replay preserve the dependent view and audit trigger")


if __name__ == "__main__":
    main()
