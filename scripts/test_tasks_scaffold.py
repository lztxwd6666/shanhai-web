"""Offline Tasks starter generation, failure and retry fixtures."""
import contextlib
import io
import json
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import new

SCRIPTS = Path(__file__).resolve().parent


class TasksScaffoldTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.parent = Path(directory.name)
        self.target = self.parent / "my-api"

    def generate(self):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / "new.py"), str(self.target)],
            capture_output=True,
            text=True,
            timeout=5,
        )

    def invoke_with_copy(self, copy):
        output = io.StringIO()
        errors = io.StringIO()
        with (
            patch.object(sys, "argv", ["new.py", str(self.target)]),
            patch.object(new.shutil, "copyfile", side_effect=copy),
            contextlib.redirect_stdout(output),
            contextlib.redirect_stderr(errors),
            self.assertRaises(SystemExit) as stopped,
        ):
            new.main()
        return stopped.exception.code, output.getvalue(), errors.getvalue()

    def test_failed_source_read_leaves_no_project_and_a_real_retry_succeeds(self):
        original = new.shutil.copyfile

        def copy(source, destination):
            if source.name == "main.mbt":
                raise OSError("fixture source read failed")
            return original(source, destination)

        status, output, errors = self.invoke_with_copy(copy)
        self.assertEqual(status, 1)
        self.assertEqual(output, "")
        self.assertIn("no project files published", errors)
        self.assertIn("fixture source read failed", errors)
        self.assertEqual(list(self.parent.iterdir()), [])

        retried = self.generate()
        self.assertEqual(retried.returncode, 0, retried.stderr)
        self.assertTrue((self.target / "cmd/main/main.mbt").is_file())
        self.assertEqual([p.name for p in self.parent.iterdir()], [self.target.name])
        token = self.target / ".local-token"
        self.assertEqual(stat.S_IMODE(token.stat().st_mode), 0o600)
        self.assertEqual(token.stat().st_size, 65)
        verified = subprocess.run(
            [sys.executable, str(SCRIPTS / "shanhai.py"), "tasks-check", str(self.target)],
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertEqual(verified.returncode, 0, verified.stderr)
        self.assertTrue(json.loads(verified.stdout)["workspace_matches_checkout"])

    def test_destination_created_during_preparation_is_left_untouched(self):
        original = new.shutil.copyfile
        sentinel = self.target / "existing.txt"

        def copy(source, destination):
            if source.name == "moon.pkg":
                self.target.mkdir()
                sentinel.write_text("keep me\n", encoding="utf-8")
            return original(source, destination)

        status, output, errors = self.invoke_with_copy(copy)
        self.assertEqual(status, 2)
        self.assertEqual(output, "")
        self.assertIn("refusing to overwrite", errors)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep me\n")
        self.assertEqual(list(self.target.iterdir()), [sentinel])
        self.assertEqual(list(self.parent.iterdir()), [self.target])


if __name__ == "__main__":
    unittest.main()
