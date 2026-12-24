"""Offline Tasks starter generation, failure and retry fixtures."""
import contextlib
import io
import json
import re
import shlex
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import unquote, urlsplit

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

    def test_generated_readme_pairs_commands_and_links_from_nested_project(self):
        parent = self.parent / "Developer projects" / "nested examples"
        parent.mkdir(parents=True)
        self.target = parent / "my-api"
        generated = self.generate()
        self.assertEqual(generated.returncode, 0, generated.stderr)
        readme = (self.target / "README.md").read_text(encoding="utf-8")

        def snapshot():
            return {p.relative_to(self.target): p.read_bytes()
                    for p in self.target.rglob("*") if p.is_file()}

        before = snapshot()
        paths = {
            "development guide": ("docs/DEVELOPMENT-LOOP.md", "run-the-foreground-development-loop"),
            "Tasks example": ("examples/tasks/README.md", ""),
        }
        for label, (file, fragment) in paths.items():
            link = re.search(rf"\[{label}\]\(([^)]+)\)", readme)
            self.assertIsNotNone(link)
            url = urlsplit(link.group(1))
            destination = (self.target / unquote(url.path)).resolve()
            self.assertEqual(destination, SCRIPTS.parent / file)
            self.assertTrue(destination.is_file())
            self.assertEqual(url.fragment, fragment)
            if fragment:
                expected_title = "## Run the foreground development loop"
                self.assertIn(expected_title, destination.read_text(encoding="utf-8").splitlines())

        check, = (shlex.split(line) for line in readme.splitlines() if " tasks-check " in line)
        self.assertEqual(check[0], "python3")
        self.assertEqual((self.target / check[1]).resolve(), SCRIPTS / "shanhai.py")
        self.assertEqual(check[2:], ["tasks-check", "."])
        dev, = (shlex.split(line) for line in readme.splitlines() if " dev . " in line)
        self.assertEqual(dev, [*check[:2], "dev", ".", "--port", "8080"])
        verified = subprocess.run(check, cwd=self.target, capture_output=True, text=True, timeout=5)
        self.assertEqual(verified.returncode, 0, verified.stderr)
        self.assertTrue(json.loads(verified.stdout)["workspace_matches_checkout"])
        self.assertEqual(snapshot(), before)

    def test_quickstart_curl_examples_do_not_target_a_guessed_task(self):
        # A generated project keeps its SQLite file across manual restarts.
        # Fixed IDs are fine in prose but never in its copyable CRUD commands.
        readme = (SCRIPTS.parent / "examples/tasks/README.md").read_text()
        section = readme.split("## Try the API\n", 1)[1].split("\n## ", 1)[0]
        examples = "\n".join(re.findall(r"```sh\n(.*?)\n```", section, re.S))
        self.assertIn("DELETE", examples)
        self.assertNotRegex(examples, r"/api/tasks/[0-9]+\b")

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
