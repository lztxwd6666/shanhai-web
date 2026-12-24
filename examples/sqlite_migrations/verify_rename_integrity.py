"""A reviewed reverse rename must not publish existing SQLite integrity errors."""

from contextlib import closing
import hashlib
from pathlib import Path
import sqlite3
import tempfile
import unittest

from verify_copy import assert_unchanged, migrate, write_sql
from verify_rename import FIRST, RENAME, readback, seed


def seed_forward(source, note_id, quantity):
    kept = seed(source)
    with closing(sqlite3.connect(source)) as db, db:
        # Normal legacy imports may have been loaded without constraint checks.
        db.execute("PRAGMA foreign_keys = OFF")
        db.execute(RENAME.decode())
        db.execute("INSERT INTO schema_migrations VALUES (5, 'Rename label', ?, 456)",
                   (hashlib.sha256(RENAME).hexdigest(),))
        db.execute("CREATE TABLE note_tags(note_id INTEGER REFERENCES notes(id),"
                   " quantity INTEGER NOT NULL CHECK(quantity >= 0))")
        db.execute("PRAGMA ignore_check_constraints = ON")
        db.execute("INSERT INTO note_tags VALUES (?, ?)", (note_id, quantity))
        db.execute("PRAGMA ignore_check_constraints = OFF")
        assert bool(db.execute("PRAGMA main.foreign_key_check").fetchall()) == (note_id != 1)
        assert (db.execute("PRAGMA main.quick_check(1)").fetchall() == [("ok",)]) == (quantity >= 0)
    return kept


class RenameIntegrityTests(unittest.TestCase):
    def test_copy_publication_requires_clean_foreign_keys_and_quick_check(self):
        for note, quantity, error in (
            (9, 4, b"migration copy has foreign-key violations"),
            (1, -1, b"migration copy did not pass SQLite quick_check"),
            (1, 4, None),
        ):
            with self.subTest(note=note, quantity=quantity), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                source, dest = root / "forward.sqlite3", root / "reversed.sqlite3"
                kept = seed_forward(source, note, quantity)
                original = source.read_bytes()
                steps = ("--step", "2", "Original label", write_sql(root, "first.sql", FIRST),
                         "--step", "5", "Rename label", write_sql(root, "rename.sql", RENAME))
                reverse = ("--reverse-rename", "5", "notes", "title", "label")
                review = migrate(source, steps, *reverse, "--review-copy", str(dest))
                self.assertFalse(dest.exists())
                apply = (*reverse, "--apply-copy", str(dest), "--approve-review", review["review_sha256"])
                try:
                    if error:
                        migrate(source, steps, *apply, expected_status=1, diagnostic=error)
                        self.assertFalse(dest.exists())
                    else:
                        result = migrate(source, steps, *apply)
                        self.assertEqual(result["reversed"], review["reversal"])
                        self.assertEqual(readback(dest, "label"), [kept])
                        with closing(sqlite3.connect(dest.as_uri() + "?mode=ro", uri=True)) as db:
                            self.assertEqual(db.execute("SELECT * FROM note_tags").fetchall(), [(1, 4)])
                            self.assertEqual(db.execute("PRAGMA main.foreign_key_check").fetchall(), [])
                finally:
                    assert_unchanged(source, original)


if __name__ == "__main__":
    unittest.main()
