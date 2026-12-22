"""Offline input and read-only CLI fixtures for the SQLite migration preview."""

import argparse
import contextlib
import io
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import migrate
import migration_copy
from sqlite_snapshot import SnapshotError


class MigrationPreviewTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.sql = self.root / "create notes.sql"
        self.content = "-- Café\r\nCREATE TABLE notes (id INTEGER PRIMARY KEY);\r\n".encode()
        self.sql.write_bytes(self.content)
        self.step = ["2", "Create notes", str(self.sql)]
        self.parser = argparse.ArgumentParser()
        migrate.add_arguments(self.parser)

    def test_reverse_rename_requires_one_exact_inverse_statement(self):
        reversal = migrate.read_reversal(["5", "notes", "title", "label"])
        for sql in (
            'ALTER TABLE notes RENAME COLUMN label TO title;\n',
            ' alter table "main" . "Notes" rename column "Label" to "Title" ',
        ):
            migrate.check_forward_rename([{"version": "5", "sql": sql}], reversal)
        for sql in (
            'ALTER TABLE notes RENAME COLUMN title TO label;',
            'ALTER TABLE stage.notes RENAME COLUMN label TO title;',
            'ALTER TABLE notes RENAME COLUMN label TO headline;',
            'ALTER TABLE notes RENAME COLUMN label TO title; CREATE INDEX title_idx ON notes(title);',
            '-- migration\nALTER TABLE notes RENAME COLUMN label TO title;',
        ):
            with self.subTest(sql=sql), self.assertRaisesRegex(migrate.PreviewError, "single matching"):
                migrate.check_forward_rename([{"version": "5", "sql": sql}], reversal)

    def test_index_reversal_is_one_ordinary_create(self):
        inverse = migrate.read_index_reversal(["5", "notes", "notes_title_idx", "title"])
        self.assertEqual(inverse["statement"], 'DROP INDEX main."notes_title_idx"')
        for sql in (
            "CREATE INDEX notes_title_idx ON notes(title);\n",
            ' create index "main" . "Notes_title_idx" on "Notes" ( "Title" ) ',
        ):
            migrate.check_index_sql(sql, inverse)
        for sql in (
            "CREATE UNIQUE INDEX notes_title_idx ON notes(title)",
            "CREATE INDEX notes_title_idx ON notes(title DESC)",
            "CREATE INDEX notes_title_idx ON notes(title) WHERE title IS NOT NULL",
            "CREATE INDEX notes_title_idx ON notes(title, id)",
        ):
            with self.subTest(sql=sql), self.assertRaisesRegex(migrate.PreviewError, "single matching"):
                migrate.check_index_sql(sql, inverse)

    def test_compound_reverse_apply_does_not_run_native_write(self):
        reversal = migrate.read_reversal(["5", "notes", "title", "label"])
        steps = [{"version": "5", "sql": (
            "ALTER TABLE notes RENAME COLUMN label TO title; "
            "CREATE INDEX title_idx ON notes(title);"
        )}]
        digest = "a" * 64  # Unit stub only; no real approval or database.
        args = argparse.Namespace(apply_copy=self.root / "new", approve_review=digest)
        with patch.object(migration_copy, "run_working_copy") as native:
            with self.assertRaisesRegex(migrate.PreviewError, "single matching"):
                migrate.reversal_report(
                    args, self.root, self.sql, args.apply_copy, self.sql,
                    (), digest, reversal, steps,
                )
            native.assert_not_called()

    def test_retains_the_exact_sql_bytes_and_accepts_large_versions(self):
        version = "9223372036854775807"
        steps = migrate.read_plan([[version, "Initial", str(self.sql)]])
        self.assertEqual(steps, [{"version": version, "name": "Initial", "sql": self.content.decode()}])
        self.assertEqual(steps[0]["sql"].encode(), self.content)

    def test_version_must_be_canonical_and_unique(self):
        for version in ("02", "+2", "-0", " 2", "9223372036854775808"):
            with self.subTest(version=version), self.assertRaisesRegex(migrate.PreviewError, "canonical"):
                migrate.read_plan([[version, "Notes", str(self.sql)]])
        with self.assertRaisesRegex(migrate.PreviewError, "duplicate migration version 2"):
            migrate.read_plan([self.step, self.step])

    def test_rejects_excessive_count_and_sql_before_reading_extra_data(self):
        with patch.object(migrate, "read_sql") as read:
            with self.assertRaisesRegex(migrate.PreviewError, "between 1 and 64"):
                migrate.read_plan([self.step] * 65)
            read.assert_not_called()
        with patch.object(migrate, "MAX_SQL_BYTES", len(self.content) - 1):
            with self.assertRaisesRegex(migrate.PreviewError, "per-step"):
                migrate.read_plan([self.step])
        with patch.object(migrate, "MAX_PLAN_SQL_BYTES", len(self.content) * 2 - 1):
            with self.assertRaisesRegex(migrate.PreviewError, "total limit"):
                migrate.read_plan([self.step, ["3", "More", str(self.sql)]])

    def test_nonregular_files_and_invalid_sql_text_are_rejected(self):
        with self.assertRaisesRegex(SnapshotError, "regular file"):
            migrate.read_plan([["2", "Notes", str(self.root)]])
        for content, diagnostic in ((b"\xff", "valid UTF-8"), (b"select\0 X", "must not contain NUL")):
            with self.subTest(diagnostic=diagnostic):
                self.sql.write_bytes(content)
                with self.assertRaisesRegex(migrate.PreviewError, diagnostic):
                    migrate.read_plan([self.step])

    def test_manifest_reuses_step_validation(self):
        plan = self.root / "plan.json"
        plan.write_text(json.dumps({
            "schema_version": 1, "steps": [["2", "Create notes", self.sql.name]],
        }), encoding="utf-8")
        self.assertEqual(migrate.read_plan(migrate.read_manifest(plan)),
                         migrate.read_plan([self.step]))
        with self.assertRaises(SystemExit):
            self.parser.parse_args(["--sqlite", "not-opened.sqlite3", "--plan", str(plan),
                                    "--step", *self.step])

    def test_manifest_refuses_invalid_shape_before_sql_or_database(self):
        plan = self.root / "plan.json"
        for document in (
            {"schema_version": 2, "steps": []},
            {"schema_version": True, "steps": [["2", "Notes", self.sql.name]]},
            {"schema_version": 1, "steps": []},
            {"schema_version": 1, "steps": [[2, "Notes", self.sql.name]]},
            {"schema_version": 1, "steps": [["2", "Notes", ""]]},
            {"schema_version": 1, "steps": [["2", "Notes", "../notes.sql"]]},
        ):
            plan.write_text(json.dumps(document), encoding="utf-8")
            with self.subTest(document=document), self.assertRaises(migrate.PreviewError):
                migrate.read_manifest(plan)
        plan.write_bytes(b'{"schema_version":1,"schema_version":1,"steps":[]}')
        with self.assertRaisesRegex(migrate.PreviewError, "duplicate"):
            migrate.read_manifest(plan)
        plan.write_bytes(b" " * (migrate.MAX_MANIFEST_BYTES + 1))
        with self.assertRaisesRegex(migrate.PreviewError, "64 KiB"):
            migrate.read_manifest(plan)

    def test_uses_a_private_snapshot_and_data_plan_not_the_original_paths(self):
        database = self.root / "release copy.sqlite3"
        conn = sqlite3.connect(database)
        try:
            conn.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY)")
        finally:
            conn.close()
        original = database.read_bytes()
        args = self.parser.parse_args(["--sqlite", str(database), "--step", *self.step])
        report = b'{"schema_version":1,"pending":[]}\n'
        output = io.BytesIO()
        stdout = io.TextIOWrapper(output, encoding="utf-8")

        def verify_private(snapshot, plan, target, *, allow_empty_schema):
            self.assertTrue(allow_empty_schema)
            self.assertNotEqual(snapshot, database)
            self.assertEqual(snapshot.read_bytes(), original)
            self.assertEqual(target.parent, snapshot.parent)
            self.assertEqual(plan.parent, snapshot.parent)
            self.assertEqual(json.loads(plan.read_bytes())[0]["sql"].encode(), self.content)
            return report

        with patch.object(migrate, "native_preview", side_effect=verify_private):
            with contextlib.redirect_stdout(stdout):
                self.assertEqual(migrate.report(self.parser, args), 0)
                stdout.flush()
        self.assertEqual(output.getvalue(), report)
        self.assertEqual(database.read_bytes(), original)
        self.assertEqual(sorted(self.root.iterdir()), sorted([self.sql, database]))

    def test_copy_output_rejects_source_sidecars_and_existing_aliases(self):
        source = self.root / "database.sqlite3"
        source.write_bytes(b"existing source")
        alias = self.root / "link.sqlite3"
        alias.symlink_to(source)
        for path, diagnostic in (
            (source, "alias the source"),
            (source.with_name(source.name + "-journal"), "alias the source"),
            (self.root / "copy.sqlite3-WAL", "sidecar suffix"),
            (alias, "refusing to overwrite"),
        ):
            with self.subTest(path=path), self.assertRaisesRegex(migration_copy.CopyError, diagnostic):
                migration_copy.check_destination(source, path)
        self.assertEqual(source.read_bytes(), b"existing source")

    def test_no_in_place_apply_or_default_database(self):
        runner = Path(__file__).with_name("shanhai.py")
        for options in (
            ("--step", *self.step),
            ("--sqlite", str(self.root / "not-opened.sqlite3"), "--step", *self.step,
             "--apply", str(self.root / "no-output.sqlite3"), "--approve-review", "f" * 64),
            ("--sqlite", str(self.root / "not-opened.sqlite3"), "--step", *self.step,
             "--apply-copy", str(self.root / "no-output.sqlite3")),
            ("--sqlite", str(self.root / "not-opened.sqlite3"), "--step", *self.step,
             "--approve-review", "f" * 64),
        ):
            result = subprocess.run(
                [sys.executable, "-B", runner, "migrate", *options], timeout=5, capture_output=True,
            )
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertEqual(result.stdout, b"")
        self.assertEqual(list(self.root.iterdir()), [self.sql])


if __name__ == "__main__":
    unittest.main()
