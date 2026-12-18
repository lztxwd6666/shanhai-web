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

    def test_change_exit_status_is_opt_in_and_preserves_json(self):
        for expected in (0, 3):
            with self.subTest(expected=expected):
                if expected == 3:
                    (self.framework[0] / "utilities.mbt").touch()
                default = self.tool("workspace-plan", *self.modules())
                self.assertEqual(default.returncode, 0, default.stderr)
                self.assertEqual(json.loads(default.stdout)["rebuild"], expected == 3)
                opted_in = self.tool(
                    "workspace-plan", "--exit-code-on-change", *self.modules(),
                )
                self.assertEqual(opted_in.returncode, expected, opted_in.stderr)
                self.assertEqual(opted_in.stdout, default.stdout)
                self.assertEqual(opted_in.stderr, "")

    def test_workspace_test_profile_tracks_sibling_tests_without_mixing_baselines(self):
        app, framework = self.app[0], self.framework[0]
        for project in (app, framework):
            (project / "example_test.mbt").write_text("original fixture", encoding="utf-8")
        saved = []
        for label, project in (("app", app), ("framework", framework)):
            captured = self.tool("inputs", project, "--include-tests")
            self.assertEqual(captured.returncode, 0, captured.stderr)
            baseline = self.root / f"{label} tests.json"
            baseline.write_text(captured.stdout, encoding="utf-8")
            saved.extend(("--module", label, project, baseline))
        unchanged = self.tool("workspace-plan", "--include-tests", *saved)
        self.assertEqual(unchanged.returncode, 0, unchanged.stderr)
        self.assertFalse(json.loads(unchanged.stdout)["rebuild"])

        (framework / "example_test.mbt").write_text("edited fixture", encoding="utf-8")
        changed = self.tool("workspace-plan", "--include-tests", *saved)
        self.assertEqual(changed.returncode, 0, changed.stderr)
        plan = json.loads(changed.stdout)
        self.assertTrue(plan["rebuild"])
        self.assertFalse(plan["modules"]["app"]["rebuild"])
        self.assertEqual(plan["modules"]["framework"]["changed"], ["example_test.mbt"])
        opted_in = self.tool(
            "workspace-plan", "--include-tests", "--exit-code-on-change", *saved,
        )
        self.assertEqual(opted_in.returncode, 3, opted_in.stderr)
        self.assertEqual(opted_in.stdout, changed.stdout)

        mixed = self.tool(
            "workspace-plan", "--include-tests", *saved[:4], "--module", "framework", *self.framework,
        )
        self.assertEqual(mixed.returncode, 1)
        self.assertEqual(mixed.stdout, "")
        self.assertIn("workspace plan framework", mixed.stderr)
        self.assertIn("capture a baseline with --include-tests", mixed.stderr)

    def test_invalid_second_comparison_never_prints_a_partial_plan(self):
        (self.app[0] / "main.mbt").touch()
        self.framework[1].write_text("not a snapshot", encoding="utf-8")
        for flags in ((), ("--exit-code-on-change",)):
            with self.subTest(flags=flags):
                failed = self.tool("workspace-plan", *flags, *self.modules())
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

        missing = self.tool("workspace-plan", "--exit-code-on-change")
        self.assertEqual(missing.returncode, 2)
        self.assertEqual(missing.stdout, "")
        self.assertIn("required: --module", missing.stderr)
        self.assertNotIn("unrecognized arguments", missing.stderr)


if __name__ == "__main__":
    unittest.main()
