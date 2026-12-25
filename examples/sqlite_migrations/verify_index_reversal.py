"""Verify a reviewed latest-index inverse on new disposable SQLite copies."""

from contextlib import closing
import hashlib
from pathlib import Path
import sqlite3
import stat
import tempfile

from verify_copy import apply, assert_unchanged, migrate, review, write_sql

FIRST = (b"CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT NOT NULL) STRICT;\n"
         b'CREATE VIEW "plain ""report""" AS SELECT id,title FROM notes;\n')
INDEX = b"CREATE INDEX notes_title_idx ON notes(title);\n"


def seed(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript(FIRST.decode())
        db.executemany("INSERT INTO notes VALUES (?, ?)", [(1, "Oak"), (2, "Ash")])
        db.execute(
            "CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, name TEXT NOT NULL, "
            "checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)"
        )
        row = (2, "Create notes", hashlib.sha256(FIRST).hexdigest(), 123)
        db.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)", row)
    return row


def readback(path, indexed):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT id, title FROM notes ORDER BY id").fetchall() == [(1, "Oak"), (2, "Ash")]
        assert db.execute('SELECT id,title FROM "plain ""report""" ORDER BY id').fetchall() == [(1, "Oak"), (2, "Ash")]
        indexes = db.execute("PRAGMA index_list(notes)").fetchall()
        if indexed:
            assert [(row[1], row[2], row[3], row[4]) for row in indexes] == [
                ("notes_title_idx", 0, "c", 0),
            ]
            assert db.execute("PRAGMA index_info(notes_title_idx)").fetchall() == [(0, 1, "title")]
        else:
            assert indexes == [], indexes
        assert db.execute("PRAGMA foreign_key_check").fetchall() == []
        assert db.execute("PRAGMA quick_check(1)").fetchall() == [("ok",)]
        return db.execute(
            "SELECT version, name, checksum, applied_at FROM schema_migrations ORDER BY version"
        ).fetchall()


def refuse_unreadable_views(root, plan, inverse):
    for dependent in (True, False):
        label = "dependent" if dependent else "unresolved"
        source = root / f"{label}.sqlite3"
        target = root / f"{label}-inverse.sqlite3"
        first = seed(source)
        with closing(sqlite3.connect(source)) as db, db:
            db.executescript(INDEX.decode("ascii"))
            db.execute("INSERT INTO schema_migrations VALUES (5, 'Index titles', ?, 456)",
                       (hashlib.sha256(INDEX).hexdigest(),))
            if dependent:
                db.execute('CREATE VIEW "indexed ""report""" AS '
                           'SELECT id,title FROM notes INDEXED BY notes_title_idx')
                assert db.execute('SELECT id,title FROM "indexed ""report""" ORDER BY id').fetchall() == [
                    (1, "Oak"), (2, "Ash"),
                ]
            else:
                db.execute("CREATE VIEW unavailable AS SELECT id FROM absent_table")
        original = source.read_bytes()
        if dependent:
            approval = migrate(source, plan, "--review-copy", str(target), *inverse)
            migrate(source, plan, "--apply-copy", str(target),
                    "--approve-review", approval["review_sha256"], *inverse,
                    expected_status=1,
                    diagnostic=b'could not prepare main view "indexed \\"report\\"" after index removal')
            with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as db:
                assert db.execute('SELECT id,title FROM "indexed ""report""" ORDER BY id').fetchall() == [
                    (1, "Oak"), (2, "Ash"),
                ]
        else:
            migrate(source, plan, "--review-copy", str(target), *inverse,
                    expected_status=1,
                    diagnostic=b'could not prepare main view "unavailable" before index removal')
        assert not target.exists()
        assert readback(source, True) == [
            first, (5, "Index titles", hashlib.sha256(INDEX).hexdigest(), 456),
        ]
        assert_unchanged(source, original)


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-index-rehearsal-") as work:
        root = Path(work)
        source = root / "source.sqlite3"
        indexed = root / "indexed.sqlite3"
        reversed_copy = root / "without-index.sqlite3"
        replayed = root / "replayed.sqlite3"
        first_row = seed(source)
        source_bytes = source.read_bytes()
        plan = (
            "--step", "2", "Create notes", write_sql(root, "first.sql", FIRST),
            "--step", "5", "Index titles", write_sql(root, "index.sql", INDEX),
        )
        forward = review(source, plan, indexed)
        assert apply(source, plan, indexed, forward["review_sha256"])["applied"] == [
            {"version": "5", "name": "Index titles"},
        ]
        index_rows = readback(indexed, True)
        assert index_rows[0] == first_row
        assert index_rows[1][:3] == (5, "Index titles", hashlib.sha256(INDEX).hexdigest())
        indexed_bytes = indexed.read_bytes()
        inverse = ("--reverse-index", "5", "notes", "notes_title_idx", "title")
        approval = migrate(indexed, plan, "--review-copy", str(reversed_copy), *inverse)
        entry = {"version": "5", "statement": 'DROP INDEX main."notes_title_idx"'}
        assert approval["reversal"] == [entry]
        assert approval["catalog_sql"] == "CREATE INDEX notes_title_idx ON notes(title)"
        assert not reversed_copy.exists()
        migrate(indexed, plan, "--apply-copy", str(reversed_copy),
                "--approve-review", forward["review_sha256"], *inverse,
                expected_status=1, diagnostic=b"index review no longer matches")
        assert not reversed_copy.exists()
        assert_unchanged(indexed, indexed_bytes)
        applied = migrate(indexed, plan, "--apply-copy", str(reversed_copy),
                          "--approve-review", approval["review_sha256"], *inverse)
        assert applied["reversed"] == [entry]
        assert stat.S_IMODE(reversed_copy.stat().st_mode) == 0o600
        assert readback(reversed_copy, False) == [first_row]
        assert migrate(reversed_copy, plan)["pending"] == [
            {"version": "5", "name": "Index titles"},
        ]
        reversed_bytes = reversed_copy.read_bytes()
        replay = review(reversed_copy, plan, replayed)
        assert apply(reversed_copy, plan, replayed, replay["review_sha256"])["applied"] == [
            {"version": "5", "name": "Index titles"},
        ]
        assert readback(replayed, True)[0] == first_row
        assert readback(replayed, True)[1][:3] == index_rows[1][:3]
        assert_unchanged(source, source_bytes)
        assert_unchanged(indexed, indexed_bytes)
        assert_unchanged(reversed_copy, reversed_bytes)
        refuse_unreadable_views(root, plan, inverse)
    print("reviewed index inverse + forward replay: exact rows, ledger, index, ordinary views and source copies verified; unreadable views refused")


if __name__ == "__main__":
    main()
