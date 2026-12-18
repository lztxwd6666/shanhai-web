"""Offline fixtures for bounded SQLite snapshot generation and publication."""
import argparse
import contextlib
import io
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import generate
import sqlite_snapshot


class GenerateSqliteTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.database = self.root / "schema file.sqlite3"
        self.snapshot = self.root / "private.sqlite3"
        connection = sqlite3.connect(self.database)
        try:
            connection.execute("CREATE TABLE notes(id INTEGER PRIMARY KEY) STRICT")
            connection.commit()
        finally:
            connection.close()

    def test_copy_is_exact_and_keeps_the_input_unmodified(self):
        original = self.database.read_bytes()
        generate.copy_snapshot(self.database, self.snapshot)
        self.assertEqual(self.snapshot.read_bytes(), original)
        self.assertEqual(self.database.read_bytes(), original)
        self.assertNotEqual(self.snapshot.stat().st_ino, self.database.stat().st_ino)
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), [self.snapshot.name, self.database.name])

    def test_closed_wal_database_is_rejected_even_without_sidecars(self):
        connection = sqlite3.connect(self.database)
        try:
            self.assertEqual(connection.execute("PRAGMA journal_mode=WAL").fetchone(), ("wal",))
        finally:
            connection.close()
        self.assertFalse(Path(f"{self.database}-wal").exists())
        with self.assertRaisesRegex(sqlite_snapshot.SnapshotError, "WAL is not supported"):
            generate.copy_snapshot(self.database, self.snapshot)
        self.assertFalse(self.snapshot.exists())

    def test_journal_or_oversized_snapshot_is_rejected_before_output(self):
        connection = sqlite3.connect(self.database)
        try:
            connection.execute("BEGIN IMMEDIATE")
            connection.execute("INSERT INTO notes DEFAULT VALUES")
            self.assertTrue(Path(f"{self.database}-journal").is_file())
            with self.assertRaisesRegex(sqlite_snapshot.SnapshotError, "without sidecars"):
                generate.copy_snapshot(self.database, self.snapshot)
        finally:
            connection.rollback()
            connection.close()
        with patch.object(sqlite_snapshot, "MAX_SNAPSHOT_BYTES", 100):
            with self.assertRaisesRegex(sqlite_snapshot.SnapshotError, "preview limit"):
                generate.copy_snapshot(self.database, self.snapshot)
        self.assertFalse(self.snapshot.exists())

    def test_publication_is_complete_and_never_replaces_a_file(self):
        output = self.root / "model.mbt"
        generate.publish(output, b"first source\n")
        self.assertEqual(output.read_bytes(), b"first source\n")
        with self.assertRaisesRegex(generate.GenerateError, "refusing to overwrite"):
            generate.publish(output, b"other source\n")
        self.assertEqual(output.read_bytes(), b"first source\n")
        self.assertEqual(list(self.root.glob(".shanhai-generate-*")), [])

    def test_cli_defaults_to_preview_and_supports_an_explicit_new_output(self):
        parser = argparse.ArgumentParser()
        generate.add_arguments(parser)
        arguments = ["--sqlite", str(self.database), "--table", "notes", "--name", "Note"]
        output = self.root / "model.mbt"
        data = io.BytesIO()
        captured = io.TextIOWrapper(data, encoding="utf-8")
        with patch.object(generate, "render_sqlite", return_value=b"source\n") as render:
            with contextlib.redirect_stdout(captured):
                self.assertEqual(generate.report(parser, parser.parse_args(arguments)), 0)
                captured.flush()
                self.assertEqual(data.getvalue(), b"source\n")
            self.assertFalse(output.exists())
            self.assertNotEqual(render.call_args.args[0], self.database)
            self.assertEqual(render.call_args.args[1:3], ("notes", "Note"))
            result = generate.report(parser, parser.parse_args([*arguments, "--output", str(output)]))
            self.assertEqual(result, 0)
        self.assertEqual(output.read_bytes(), b"source\n")

    def test_output_cannot_create_a_sidecar_for_the_source_database(self):
        parser = argparse.ArgumentParser()
        generate.add_arguments(parser)
        output = Path(f"{self.database}-wal")
        args = parser.parse_args([
            "--sqlite", str(self.database), "--table", "notes", "--name", "Note",
            "--output", str(output),
        ])
        sink = io.StringIO()
        with patch.object(generate, "copy_snapshot") as copy, contextlib.redirect_stderr(sink):
            with self.assertRaises(SystemExit) as stopped:
                generate.report(parser, args)
        self.assertEqual(stopped.exception.code, 1)
        self.assertIn("SQLite sidecar path", sink.getvalue())
        copy.assert_not_called()
        self.assertFalse(output.exists())

    def test_renderer_passes_database_table_and_row_as_distinct_arguments(self):
        result = subprocess.CompletedProcess([], 0, b"rendered source\n", b"")
        target = self.root / "separate build"
        with patch.object(generate.subprocess, "run", return_value=result) as invoked:
            actual = generate.render_sqlite(self.snapshot, "archive_notes", "ArchiveNote", target)
        self.assertEqual(actual, result.stdout)
        argv = invoked.call_args.args[0]
        self.assertEqual(argv[-4:], ["--", str(self.snapshot), "archive_notes", "ArchiveNote"])
        self.assertIn("--frozen", argv)
        self.assertNotIn("shell", invoked.call_args.kwargs)


if __name__ == "__main__":
    unittest.main()
