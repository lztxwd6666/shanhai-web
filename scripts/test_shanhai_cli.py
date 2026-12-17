"""Offline tests for the read-only Shanhai command front-end."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


class ShanhaiCliTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.parent = Path(directory.name)

    def tool(self, name, *args):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / name), *args],
            capture_output=True,
            text=True,
            timeout=5,
        )

    def front(self, *args):
        return self.tool("shanhai.py", *args)

    def test_help_lists_only_the_read_only_commands_and_their_options(self):
        top = self.front("--help")
        self.assertEqual(top.returncode, 0, top.stderr)
        self.assertIn("{inputs,tasks-check,workspace-plan}", top.stdout)
        inputs = self.front("inputs", "--help")
        self.assertEqual(inputs.returncode, 0, inputs.stderr)
        self.assertIn("--exit-code-on-change", inputs.stdout)
        tasks = self.front("tasks-check", "--help")
        self.assertEqual(tasks.returncode, 0, tasks.stderr)
        self.assertIn("--plan-against", tasks.stdout)

    def test_inputs_preserves_standalone_output_and_exit_status(self):
        app = self.parent / "service with spaces"
        app.mkdir()
        (app / "moon.mod").write_text('name = "local/service"\n', encoding="utf-8")
        original = self.tool("dev_inputs.py", app)
        self.assertEqual(original.returncode, 0, original.stderr)
        snapshot = self.front("inputs", app)
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        self.assertEqual(snapshot.stdout, original.stdout)

        baseline = self.parent / "baseline.json"
        baseline.write_text(snapshot.stdout, encoding="utf-8")
        (app / "main.mbt").touch()
        options = (app, "--plan-against", baseline, "--exit-code-on-change")
        direct = self.tool("dev_inputs.py", *options)
        wrapped = self.front("inputs", *options)
        self.assertEqual(wrapped.returncode, 3, wrapped.stderr)
        self.assertEqual(wrapped.returncode, direct.returncode)
        self.assertEqual(wrapped.stdout, direct.stdout)
        self.assertEqual(json.loads(wrapped.stdout)["added"], ["main.mbt"])

        missing = self.front("inputs", self.parent / "missing")
        self.assertEqual(missing.returncode, 1)
        self.assertEqual(missing.stdout, "")
        misuse = self.front("inputs", app, "--exit-code-on-change")
        self.assertEqual(misuse.returncode, 2)
        self.assertIn("requires --plan-against", misuse.stderr)

    def test_tasks_check_preserves_standalone_output_with_plan(self):
        app = self.parent / "my-api"
        created = self.tool("new.py", app)
        self.assertEqual(created.returncode, 0, created.stderr)
        baseline = self.parent / "baseline.json"
        snapshot = self.tool("dev_inputs.py", app)
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        baseline.write_text(snapshot.stdout, encoding="utf-8")
        options = (app, "--plan-against", baseline)
        direct = self.tool("check_tasks.py", *options)
        wrapped = self.front("tasks-check", *options)
        self.assertEqual(wrapped.returncode, 0, wrapped.stderr)
        self.assertEqual(wrapped.returncode, direct.returncode)
        self.assertEqual(wrapped.stdout, direct.stdout)
        self.assertFalse(json.loads(wrapped.stdout)["plan"]["rebuild"])

    def test_unknown_command_does_not_generate_or_cache_anything(self):
        shadow = self.parent / "tools"
        shadow.mkdir()
        for name in ("shanhai.py", "check_tasks.py", "dev_inputs.py", "new.py", "workspace_plan.py"):
            script = SCRIPTS / name
            if script.is_file():
                shutil.copyfile(script, shadow / name)
        target = self.parent / "not-created"
        result = subprocess.run(
            [sys.executable, str(shadow / "shanhai.py"), "new", target],
            capture_output=True,
            text=True,
            timeout=5,
            env={key: value for key, value in os.environ.items()
                 if key not in {"PYTHONDONTWRITEBYTECODE", "PYTHONPYCACHEPREFIX"}},
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("invalid choice", result.stderr)
        self.assertFalse(target.exists())
        self.assertFalse((shadow / "__pycache__").exists())


if __name__ == "__main__":
    unittest.main()
