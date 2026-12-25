"""Rehearse forward migrations that retire a table and repair its main view."""

from contextlib import closing
import hashlib
from pathlib import Path
import sqlite3
import tempfile

from verify_copy import apply, assert_unchanged, migrate, review, write_sql

VIEW = '"archive ""summary"""'
FIRST = (
    "CREATE TABLE notes (id INTEGER PRIMARY KEY);\n"
    "INSERT INTO notes VALUES (7);\n"
    "CREATE TABLE archived_notes (id INTEGER PRIMARY KEY);\n"
    f"CREATE VIEW {VIEW} AS SELECT id FROM archived_notes;\n"
).encode()
RETIRE = b"DROP TABLE archived_notes;\n"
REPAIR = f"DROP VIEW {VIEW};\nCREATE VIEW {VIEW} AS SELECT id FROM notes;\n".encode()


def ledger(db):
    return db.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall()


def verify(root):
    source = root / "before.sqlite3"
    broken = root / "unpublished.sqlite3"
    final = root / "after.sqlite3"
    plan = (
        "--step", "2", "Initial release", write_sql(root, "first.sql", FIRST),
        "--step", "5", "Retire archive", write_sql(root, "retire.sql", RETIRE),
    )
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(FIRST.decode())
        db.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, "
                   "name TEXT NOT NULL, checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)")
        db.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)",
                   (2, "Initial release", hashlib.sha256(FIRST).hexdigest(), 0))
        assert db.execute(f"SELECT * FROM {VIEW}").fetchall() == []
    original = source.read_bytes()

    # SQLite accepts this ordinary DROP TABLE and quick_check alone cannot
    # detect that the view now refers to a removed table.
    with closing(sqlite3.connect(":memory:")) as scratch:
        with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as db:
            db.backup(scratch)
        scratch.executescript(RETIRE.decode())
        assert scratch.execute("PRAGMA main.quick_check(1)").fetchall() == [("ok",)]
        try:
            scratch.execute(f"SELECT * FROM {VIEW}")
        except sqlite3.OperationalError as error:
            assert "no such table" in str(error)
        else:
            raise AssertionError("fixture must leave a broken view")

    reviewed = review(source, plan, broken)
    assert reviewed["pending"] == [{"version": "5", "name": "Retire archive"}]
    apply(source, plan, broken, reviewed["review_sha256"], expected_status=1,
          diagnostic=b'could not prepare main view "archive \\"summary\\"" after forward migrations')
    assert not list(root.glob("unpublished.sqlite3*"))
    assert_unchanged(source, original)

    # An intermediate broken view is permitted if a later migration repairs
    # it before the full reviewed plan completes.
    plan += ("--step", "7", "Repair view", write_sql(root, "repair.sql", REPAIR))
    reviewed = review(source, plan, final)
    assert apply(source, plan, final, reviewed["review_sha256"])["applied"] == reviewed["pending"]
    assert migrate(final, plan)["pending"] == []
    expected_ledger = [(version, hashlib.sha256(sql).hexdigest())
                       for version, sql in ((2, FIRST), (5, RETIRE), (7, REPAIR))]
    with closing(sqlite3.connect(final.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute(f"SELECT * FROM {VIEW}").fetchall() == [(7,)]
        assert db.execute("SELECT id FROM notes").fetchall() == [(7,)]
        assert db.execute("SELECT name FROM sqlite_schema WHERE name='archived_notes'").fetchall() == []
        assert db.execute("PRAGMA journal_mode").fetchone() == ("delete",)
        assert db.execute("PRAGMA main.foreign_key_check").fetchall() == []
        assert db.execute("PRAGMA main.quick_check(1)").fetchall() == [("ok",)]
        assert ledger(db) == expected_ledger
    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute(f"SELECT * FROM {VIEW}").fetchall() == []
        assert db.execute("SELECT id FROM notes").fetchall() == [(7,)]
        assert ledger(db) == expected_ledger[:1]
    assert_unchanged(source, original)
    assert_unchanged(final, final.read_bytes())
    for filename, sql in (("first.sql", FIRST), ("retire.sql", RETIRE), ("repair.sql", REPAIR)):
        assert (root / filename).read_bytes() == sql
    assert not list(root.glob(".shanhai-migration-*"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-forward-views-") as directory:
        verify(Path(directory))
    print("Forward migration copy: broken final view refused, later repair published, source and ledger preserved")
