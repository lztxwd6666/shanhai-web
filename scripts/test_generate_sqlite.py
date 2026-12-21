"""Offline fixtures for bounded SQLite snapshot generation and publication."""
import argparse
import contextlib
import io
import os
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

    def test_journal_created_while_rendering_invalidates_the_snapshot(self):
        connection = sqlite3.connect(self.database)
        self.addCleanup(connection.close)
        self.addCleanup(connection.rollback)

        def start_ordinary_write(*_):
            connection.execute("BEGIN IMMEDIATE")
            connection.execute("INSERT INTO notes DEFAULT VALUES")
            self.assertTrue(Path(f"{self.database}-journal").is_file())
            return b"source from the old copy"

        with patch.object(generate, "render_sqlite", side_effect=start_ordinary_write):
            with self.assertRaisesRegex(sqlite_snapshot.SnapshotError, "without sidecars"):
                generate.model_source(self.database, "notes", "Note")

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

    def check_args(self, parser, path):
        generate.add_arguments(parser)
        return parser.parse_args([
            "--sqlite", str(self.database), "--table", "notes", "--name", "Note",
            "--check", str(path),
        ])

    def test_check_compares_exact_bytes_without_publication(self):
        existing = self.root / "generated notes.mbt"
        source = b"some generated source\n"
        existing.write_bytes(source)
        parser = argparse.ArgumentParser()
        args = self.check_args(parser, existing)
        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            patch.object(generate, "render_sqlite", return_value=source),
            patch.object(generate, "COPY_CHUNK", 4),
            contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr),
        ):
            self.assertEqual(generate.report(parser, args), 0)
            self.assertEqual(stderr.getvalue(), "")
            changed = source.replace(b"some", b"same")
            existing.write_bytes(changed)
            with self.assertRaises(SystemExit) as drift:
                generate.report(parser, args)
        self.assertEqual(drift.exception.code, 3)
        self.assertIn("model differs", stderr.getvalue())
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual(existing.read_bytes(), changed)

    def test_invalid_check_paths_do_not_run_the_generator(self):
        regular = self.root / "existing.mbt"
        regular.write_bytes(b"source")
        symlink = self.root / "linked.mbt"
        symlink.symlink_to(regular)
        alias = self.root / "same-database.mbt"
        os.link(self.database, alias)
        with patch.object(generate, "render_sqlite") as render:
            for path in (self.root, self.root / "missing.mbt", symlink,
                         self.database, alias, Path(f"{self.database}-wal")):
                parser = argparse.ArgumentParser()
                args = self.check_args(parser, path)
                with self.subTest(path=path), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as rejected:
                        generate.report(parser, args)
                    self.assertEqual(rejected.exception.code, 1)
            render.assert_not_called()
        self.assertTrue(symlink.is_symlink())
        self.assertEqual(regular.read_bytes(), b"source")

    def test_replaced_check_file_reports_error_not_match_or_drift(self):
        existing = self.root / "existing.mbt"
        existing.write_bytes(b"model")
        substitute = self.root / "replacement"
        substitute.write_bytes(b"model")
        parser = argparse.ArgumentParser()
        args = self.check_args(parser, existing)

        def ordinary_editor_save(*_):
            substitute.replace(existing)
            return b"model"

        stderr = io.StringIO()
        with patch.object(generate, "render_sqlite", side_effect=ordinary_editor_save):
            with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit) as failed:
                generate.report(parser, args)
        self.assertEqual(failed.exception.code, 1)
        self.assertIn("model file changed", stderr.getvalue())
        self.assertEqual(existing.read_bytes(), b"model")

    def test_check_and_output_cannot_be_combined(self):
        parser = argparse.ArgumentParser()
        generate.add_arguments(parser)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as invalid:
            parser.parse_args([
                "--sqlite", str(self.database), "--table", "notes", "--name", "Note",
                "--check", "old.mbt", "--output", "new.mbt",
            ])
        self.assertEqual(invalid.exception.code, 2)

    def test_unified_diff_keeps_crlf_and_marks_missing_final_newline(self):
        self.assertEqual(generate.unified_model_diff(b"model\n", b"model\n"), b"")
        self.assertEqual(generate.unified_model_diff(b"model\r\n", b"model\n"),
                         b"--- existing model\n+++ generated model\n@@ -1 +1 @@\n-model\r\n+model\n")
        self.assertEqual(generate.unified_model_diff(b"old", b"new"),
                         b"--- existing model\n+++ generated model\n@@ -1 +1 @@\n"
                         b"-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n")

    def test_unified_diff_refuses_sources_over_either_limit(self):
        lines = b"line\n" * (generate.DIFF_MAX_LINES + 1)
        large = b"x" * (generate.DIFF_MAX_BYTES + 1)
        for old, new in ((lines, b"x"), (b"x", lines), (large, b"x"), (b"x", large)):
            with self.subTest(old_length=len(old), new_length=len(new)):
                with self.assertRaisesRegex(generate.GenerateError, "up to 256 KiB and 1024 lines"):
                    generate.unified_model_diff(old, new)

    def test_diff_detects_a_model_or_database_edit_after_comparison(self):
        model = self.root / "existing.mbt"
        model.write_bytes(b"initial\n")
        for changed in (model, self.database):
            with self.subTest(changed=changed), patch.object(generate, "model_source", return_value=b"new\n"):
                original = changed.read_bytes()

                def edit(*_):
                    changed.write_bytes(original + b"changed\n")
                    return b"do not emit\n"

                try:
                    with patch.object(generate, "unified_model_diff", side_effect=edit):
                        with self.assertRaisesRegex(ValueError, "changed during comparison"):
                            generate.diff_model(self.database, model, "notes", "Note")
                finally:
                    changed.write_bytes(original)

    def test_diff_cannot_be_combined_with_other_model_destinations(self):
        parser = argparse.ArgumentParser()
        generate.add_arguments(parser)
        for option in ("--output", "--check"):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as invalid:
                parser.parse_args(["--sqlite", str(self.database), "--table", "notes", "--name", "Note",
                                   "--diff", "old.mbt", option, "other.mbt"])
            self.assertEqual(invalid.exception.code, 2)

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
        formatted = subprocess.CompletedProcess([], 0, b"formatted source\n", b"")
        with patch.object(generate.subprocess, "run", side_effect=[result, formatted]) as invoked:
            actual = generate.render_sqlite(self.snapshot, "archive_notes", "ArchiveNote", target)
        self.assertEqual(actual, formatted.stdout)
        build_call, format_call = invoked.call_args_list
        argv = build_call.args[0]
        self.assertEqual(argv[-4:], ["--", str(self.snapshot), "archive_notes", "ArchiveNote"])
        self.assertIn("--frozen", argv)
        self.assertNotIn("shell", build_call.kwargs)
        self.assertEqual(format_call.args[0], ["moonfmt", "-"])
        self.assertEqual(format_call.kwargs["env"], build_call.kwargs["env"])
        self.assertEqual(format_call.kwargs["input"], result.stdout)

    def test_missing_formatter_has_an_actionable_diagnostic(self):
        with patch.object(generate.subprocess, "run", side_effect=FileNotFoundError):
            with self.assertRaisesRegex(generate.GenerateError, "moonfmt not found on PATH"):
                generate.format_source(b"rendered source\n")


if __name__ == "__main__":
    unittest.main()
