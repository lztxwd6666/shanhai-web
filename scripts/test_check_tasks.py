"""Offline CLI tests for the read-only generated Tasks workspace check."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
CHECKOUT = SCRIPTS.parent


class CheckTasksTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.parent = Path(directory.name)
        self.app = self.parent / "my-api"
        result = self.tool("new.py", self.app)
        self.assertEqual(result.returncode, 0, result.stderr)

    def tool(self, name, *args, env=None):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / name), *args],
            capture_output=True,
            text=True,
            timeout=5,
            env=env,
        )

    def check(self, *args):
        return self.tool("check_tasks.py", self.app, *args)

    def test_new_project_check_uses_optional_tracked_input_plan(self):
        workspace = self.app / "moon.work"
        original = workspace.read_bytes()
        no_plan = self.check()
        self.assertEqual(no_plan.returncode, 0, no_plan.stderr)
        report = json.loads(no_plan.stdout)
        self.assertTrue(report["workspace_matches_checkout"])
        self.assertIsNone(report["plan"])
        self.assertGreaterEqual(report["tracked_inputs"], 4)

        snapshot = self.tool("dev_inputs.py", self.app)
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        baseline = self.parent / "baseline.json"
        baseline.write_text(snapshot.stdout, encoding="utf-8")
        with (self.app / "cmd/main/routes.mbt").open("a", encoding="utf-8") as edit:
            edit.write("\n// local edit\n")
        checked = self.check("--plan-against", baseline)
        self.assertEqual(checked.returncode, 0, checked.stderr)
        self.assertEqual(
            json.loads(checked.stdout)["plan"],
            {"rebuild": True, "added": [], "changed": ["cmd/main/routes.mbt"], "removed": []},
        )
        self.assertEqual(workspace.read_bytes(), original)
        self.assertEqual(baseline.read_text(encoding="utf-8"), snapshot.stdout)

    def test_command_plan_is_fixed_argv_and_does_not_need_moon(self):
        parent = self.parent / "folder with spaces"
        parent.mkdir()
        app = parent / "my-api"
        generated = self.tool("new.py", app)
        self.assertEqual(generated.returncode, 0, generated.stderr)
        baseline = self.parent / "baseline.json"
        captured = self.tool("dev_inputs.py", app)
        self.assertEqual(captured.returncode, 0, captured.stderr)
        baseline.write_text(captured.stdout, encoding="utf-8")
        with (app / "cmd/main/tasks_wbtest.mbt").open("a", encoding="utf-8") as test_source:
            test_source.write("\n// Test files are not tracked inputs.\n")
        invocation = ("tasks-check", app, "--plan-against", baseline, "--command-plan")
        env = {**os.environ, "PATH": str(self.parent / "no-executables")}
        result = self.tool("shanhai.py", *invocation, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report["plan"]["rebuild"])
        self.assertEqual(report["command_plan"], {
            "cwd": str(app),
            "commands": {
                "check": ["moon", "check", "cmd/main", "--target", "native", "--frozen", "--deny-warn", "--no-mbti"],
                "test": ["moon", "test", "cmd/main", "--target", "native", "--frozen", "--deny-warn"],
            },
        })
        repeated = self.tool("shanhai.py", *invocation, env=env)
        self.assertEqual(repeated.returncode, 0, repeated.stderr)
        self.assertEqual(repeated.stdout, result.stdout)
        self.assertFalse((app / "_build").exists())
        self.assertFalse((app / "tasks.sqlite3").exists())
        self.assertEqual(baseline.read_text(encoding="utf-8"), captured.stdout)

    def test_dependency_plan_reports_local_override_without_rewriting_app(self):
        manifest = self.app / "moon.mod"
        original = manifest.read_text(encoding="utf-8")
        prefix = '"lztxwd6666/shanhai-web@'
        version = original.split(prefix, 1)[1].split('"', 1)[0]
        changed = original.replace(prefix + version, prefix + "1.99.8")
        manifest.write_text(changed, encoding="utf-8")
        no_moon = {**os.environ, "PATH": str(self.parent / "no-executables")}
        result = self.tool("shanhai.py", "tasks-check", self.app, "--dependency-plan", env=no_moon)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["dependency_plan"], {
            "module": "lztxwd6666/shanhai-web",
            "declared_version": "1.99.8",
            "checkout_version": version,
            "versions_match": False,
        })
        self.assertEqual(manifest.read_text(encoding="utf-8"), changed)
        self.assertFalse((self.app / "_build").exists())
        unrequested = self.check()
        self.assertEqual(unrequested.returncode, 0, unrequested.stderr)
        self.assertNotIn("dependency_plan", json.loads(unrequested.stdout))

        manifest.write_text(original, encoding="utf-8")
        exact = self.check("--dependency-plan")
        self.assertEqual(exact.returncode, 0, exact.stderr)
        self.assertTrue(json.loads(exact.stdout)["dependency_plan"]["versions_match"])

    def test_dependency_plan_requires_one_active_starter_import(self):
        manifest = self.app / "moon.mod"
        original = manifest.read_text(encoding="utf-8")
        declaration = next(line for line in original.splitlines() if '"lztxwd6666/shanhai-web@' in line)
        for edited, diagnostic in (
            (original.replace(declaration, "  // " + declaration.strip()),
             "add one lztxwd6666/shanhai-web@version import"),
            (original.replace(declaration, declaration + "\n" + declaration),
             "add one lztxwd6666/shanhai-web@version import"),
            (original.replace(declaration, '  "lztxwd6666/shanhai-web@not-a-version",'),
             "literal release version"),
        ):
            with self.subTest(diagnostic=diagnostic, edited=edited):
                manifest.write_text(edited, encoding="utf-8")
                failed = self.check("--dependency-plan", "--command-plan")
                self.assertEqual(failed.returncode, 1)
                self.assertEqual(failed.stdout, "")
                self.assertIn(diagnostic, failed.stderr)
                self.assertEqual(manifest.read_text(encoding="utf-8"), edited)

    def test_dependency_plan_is_bounded_and_ignores_line_comments(self):
        manifest = self.app / "moon.mod"
        original = manifest.read_text(encoding="utf-8")
        commented = original.replace('import {', 'import { // local framework\n  // optional dependencies')
        manifest.write_text(commented, encoding="utf-8")
        result = self.check("--dependency-plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["dependency_plan"]["versions_match"])

        oversized = (commented + "// " + " " * (64 * 1024)).encode("utf-8")
        manifest.write_bytes(oversized)
        failed = self.check("--dependency-plan")
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn("64 KiB", failed.stderr)
        self.assertEqual(manifest.read_bytes(), oversized)

    def test_command_plan_is_not_emitted_for_an_invalid_workspace(self):
        (self.app / "moon.work").write_text('members = [".", "../another"]\n', encoding="utf-8")
        failed = self.check("--command-plan")
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn("does not point to this Shanhai checkout", failed.stderr)

    def test_moved_project_requires_the_correct_local_checkout_member(self):
        nested = self.parent / "another parent"
        nested.mkdir()
        self.app = self.app.rename(nested / self.app.name)
        result = self.check()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("does not point to this Shanhai checkout", result.stderr)

        members = [".", os.path.relpath(CHECKOUT, self.app)]
        (self.app / "moon.work").write_text(
            "members = " + json.dumps(members, indent=2) + "\n", encoding="utf-8",
        )
        repaired = self.check()
        self.assertEqual(repaired.returncode, 0, repaired.stderr)

    def test_moon_formatted_workspace_accepts_only_the_same_two_members(self):
        work = self.app / "moon.work"
        member = json.dumps(os.path.relpath(CHECKOUT, self.app), ensure_ascii=False)
        canonical = f'members = [\n  ".",\n  {member},\n]\n'
        work.write_text(canonical, encoding="utf-8")
        result = self.check("--command-plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["workspace_matches_checkout"])
        self.assertEqual(work.read_text(encoding="utf-8"), canonical)

        for invalid in (
            canonical.replace(f"{member},", f"{member},,"),
            canonical.replace(f"{member},", '"../another",'),
            canonical.replace(f"{member},", f'{member}, "../extra",'),
            canonical.replace(f"{member},", f"{member}, // comment"),
        ):
            with self.subTest(invalid=invalid):
                work.write_text(invalid, encoding="utf-8")
                result = self.check("--command-plan")
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(work.read_text(encoding="utf-8"), invalid)

    def test_invocation_does_not_write_a_python_import_cache(self):
        shadow = self.parent / "tool files"
        shadow.mkdir()
        for name in ("check_tasks.py", "dev_inputs.py", "new.py"):
            shutil.copyfile(SCRIPTS / name, shadow / name)
        result = subprocess.run(
            [sys.executable, str(shadow / "check_tasks.py"), "--help"],
            capture_output=True,
            text=True,
            timeout=5,
            env={key: value for key, value in os.environ.items() if key != "PYTHONDONTWRITEBYTECODE"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((shadow / "__pycache__").exists())

    def test_missing_entry_and_custom_workspace_do_not_pass_as_generated(self):
        entry = self.app / "cmd/main/main.mbt"
        entry.rename(entry.with_name("renamed.mbt"))
        missing = self.check()
        self.assertEqual(missing.returncode, 1)
        self.assertEqual(missing.stdout, "")
        self.assertIn("cmd/main/main.mbt", missing.stderr)
        entry.with_name("renamed.mbt").rename(entry)

        (self.app / "moon.work").write_text("members = [\n", encoding="utf-8")
        invalid = self.check()
        self.assertEqual(invalid.returncode, 1)
        self.assertEqual(invalid.stdout, "")
        self.assertIn("two-member moon.work", invalid.stderr)


if __name__ == "__main__":
    unittest.main()
