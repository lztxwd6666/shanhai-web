"""Replay the public schema-diff command against disposable, closed SQLite files."""

from contextlib import closing
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest

CLI = Path(__file__).resolve().with_name("shanhai.py")


def contents(path, table):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        schema = db.execute("SELECT sql FROM sqlite_schema WHERE name=?", (table,)).fetchone()
        return schema, db.execute(f'SELECT * FROM "{table}" ORDER BY id').fetchall()


class QuotedAdditionTests(unittest.TestCase):
    def check_addition(self, declaration, values, *, accepted=True, table="books"):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            base, desired, replay = (work / (name + ".sqlite3") for name in ("base", "desired", "replay"))
            with closing(sqlite3.connect(base)) as db, db:
                # A pre-existing text default mentions the quoted spelling.
                db.execute(f"""CREATE TABLE "{table}" (id INTEGER PRIMARY KEY, tag TEXT DEFAULT '"label"') STRICT""")
                db.execute(f'INSERT INTO "{table}"(id) VALUES (7)')
            shutil.copyfile(base, desired)
            expected = f'ALTER TABLE main."{table}" ADD COLUMN {declaration};'
            with closing(sqlite3.connect(desired)) as db, db:
                db.execute(expected)
            originals = base.read_bytes(), desired.read_bytes()
            result = subprocess.run(
                [sys.executable, "-B", CLI, "schema-diff", "--from", base.name,
                 "--to", desired.name, "--table", table],
                cwd=work, capture_output=True, text=True, timeout=10,
            )
            self.assertEqual((base.read_bytes(), desired.read_bytes()), originals)
            if not accepted:
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, "")
                return
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, expected + "\n")
            shutil.copyfile(base, replay)
            with closing(sqlite3.connect(replay)) as db, db:
                db.execute(result.stdout)
            observed = contents(replay, table)
            self.assertEqual(observed, contents(desired, table))
            self.assertEqual(observed[1], [(7, '"label"', values)])
            self.assertFalse(list(work.glob("*.sqlite3-*")))

    def test_double_quoted_ordinary_column(self):
        self.check_addition('"label" TEXT', None)

    def test_bare_column_despite_quoted_name_in_an_existing_default(self):
        self.check_addition('label TEXT', None)

    def test_double_quoted_keyword_with_default(self):
        self.check_addition('"order" INTEGER NOT NULL DEFAULT 0', 0)

    def test_quoted_spelling_does_not_admit_an_unmodelled_collation(self):
        self.check_addition('"label" TEXT COLLATE NOCASE', None, accepted=False)

    def test_leading_underscore_column(self):
        self.check_addition('_revision INTEGER NOT NULL DEFAULT 0', 0)

    def test_leading_underscore_table_and_quoted_column(self):
        self.check_addition('"_label" TEXT', None, table="_books")

    def test_reserved_prefix_column_is_still_refused(self):
        self.check_addition('sqlite_revision TEXT', None, accepted=False)

    def test_reserved_table_and_non_bare_names_are_still_refused(self):
        for table in ("sqlite_schema", "schema_migrations", "9books", "MixedBooks", "_schema.books"):
            with self.subTest(table=table):
                result = subprocess.run(
                    [sys.executable, "-B", CLI, "schema-diff", "--from", "unused", "--to", "unused",
                     "--table", table], capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertIn("ordinary bare lowercase application table", result.stderr)


if __name__ == "__main__":
    unittest.main()
