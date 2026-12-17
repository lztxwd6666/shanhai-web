"""Offline CLI fixtures for comparisons of explicit local module snapshots."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


class WorkspacePlanTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.make_module("app")
        self.framework = self.make_module("framework")

    def tool(self, *args):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / "shanhai.py"), *args],
            capture_output=True,
            text=True,
            timeout=5,
        )

    def make_module(self, label):
        directory = self.root / f"{label} source"
        directory.mkdir()
        (directory / "moon.mod").write_text(f'name = "local/{label}"\n', encoding="utf-8")
        baseline = self.root / f"{label}.json"
        captured = self.tool("inputs", directory)
        self.assertEqual(captured.returncode, 0, captured.stderr)
        baseline.write_text(captured.stdout, encoding="utf-8")
        return directory, baseline

    def modules(self):
        return ("--module", "framework", *self.framework, "--module", "app", *self.app)

    def test_explicit_sibling_change_updates_aggregate_without_touching_baselines(self):
        clean = self.tool("workspace-plan", *self.modules())
        self.assertEqual(clean.returncode, 0, clean.stderr)
        self.assertFalse(json.loads(clean.stdout)["rebuild"])
        baseline = self.framework[1].read_bytes()
        (self.framework[0] / "utilities.mbt").touch()

        changed = self.tool("workspace-plan", *self.modules())
        self.assertEqual(changed.returncode, 0, changed.stderr)
        result = json.loads(changed.stdout)
        self.assertTrue(result["rebuild"])
        self.assertEqual(list(result["modules"]), ["app", "framework"])
        self.assertEqual(
            result["modules"]["app"],
            {"rebuild": False, "added": [], "changed": [], "removed": []},
        )
        self.assertEqual(
            result["modules"]["framework"],
            {"rebuild": True, "added": ["utilities.mbt"], "changed": [], "removed": []},
        )
        self.assertEqual(self.framework[1].read_bytes(), baseline)

    def test_invalid_second_comparison_never_prints_a_partial_plan(self):
        self.framework[1].write_text("not a snapshot", encoding="utf-8")
        failed = self.tool("workspace-plan", *self.modules())
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn("framework", failed.stderr)
        self.assertIn("valid JSON", failed.stderr)

    def test_member_labels_and_pair_count_are_validated_before_reading(self):
        duplicate = self.tool(
            "workspace-plan", "--module", "app", *self.app,
            "--module", "app", *self.framework,
        )
        self.assertEqual(duplicate.returncode, 2)
        self.assertEqual(duplicate.stdout, "")
        self.assertIn("duplicate module label", duplicate.stderr)

        invalid = self.tool("workspace-plan", "--module", "app label", *self.app)
        self.assertEqual(invalid.returncode, 2)
        self.assertEqual(invalid.stdout, "")
        self.assertIn("module labels need", invalid.stderr)

        too_many = self.tool(
            "workspace-plan",
            *(value for index in range(5) for value in ("--module", str(index), *self.app)),
        )
        self.assertEqual(too_many.returncode, 2)
        self.assertEqual(too_many.stdout, "")
        self.assertIn("at most 4 modules", too_many.stderr)


if __name__ == "__main__":
    unittest.main()
