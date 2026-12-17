"""Offline fixtures for the one-shot developer input scanner."""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from dataclasses import asdict
from pathlib import Path
from unittest.mock import patch

import dev_inputs
from dev_inputs import BASELINE_BYTE_LIMIT, ENTRY_LIMIT, ScanError, snapshot

TOOL = Path(__file__).with_name("dev_inputs.py").resolve()


class DevelopmentInputsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.parent = Path(temporary.name)
        self.root = self.parent / "working tree"
        self.root.mkdir()
        self.write("moon.mod", 'name = "local/watch-example"\n')

    def write(self, name, content="empty"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def paths(self):
        return [stamp.path for stamp in snapshot(self.root)]

    def cli(self, root=None, *, options=()):
        return subprocess.run(
            [sys.executable, "-B", str(TOOL), str(root or self.root), *options],
            capture_output=True,
            text=True,
            timeout=5,
        )

    def test_cli_emits_deterministic_relative_files(self):
        for name in (
            "moon.work", "cmd/moon.pkg", "cmd/main.mbt", "ffi/connect.c", "ffi/connect.h",
            "cmd/route_test.mbt", "cmd/route_wbtest.mbt", "notes.mbt.md", "tasks.sqlite3",
            "_build/compiled.mbt", "target/generated.mbt", ".git/activity.mbt",
            ".mooncakes/dependency.mbt", ".local-token", "coverage/trace.mbt",
        ):
            self.write(name)
        first = self.cli()
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(first.stdout, self.cli().stdout)
        self.assertEqual(
            [entry["path"] for entry in json.loads(first.stdout)],
            [
                "cmd/main.mbt", "cmd/moon.pkg", "ffi/connect.c", "ffi/connect.h",
                "moon.mod", "moon.work",
            ],
        )
        self.assertNotIn(str(self.parent), first.stdout)

    def test_snapshot_fits_the_baseline_budget_in_compact_form(self):
        self.write('src/"山海".mbt')
        inputs = snapshot(self.root)
        rows = [asdict(item) for item in inputs]
        compact = json.dumps(rows, separators=(",", ":")) + "\n"
        pretty = json.dumps(rows, indent=2) + "\n"
        self.assertLess(len(compact.encode("ascii")), len(pretty.encode("ascii")))
        output = io.StringIO()
        with (
            patch.object(dev_inputs, "BASELINE_BYTE_LIMIT", len(compact.encode("ascii"))),
            patch.object(sys, "argv", ["dev_inputs.py", str(self.root)]),
            contextlib.redirect_stdout(output),
        ):
            self.assertEqual(dev_inputs.main(), 0)
            self.assertEqual(output.getvalue(), compact)
            saved = self.parent / "compact.json"
            saved.write_text(output.getvalue(), encoding="utf-8")
            self.assertEqual(dev_inputs.load_baseline(saved), inputs)

    def test_snapshot_that_cannot_fit_has_no_partial_output(self):
        rows = [asdict(item) for item in snapshot(self.root)]
        compact = json.dumps(rows, separators=(",", ":"))
        output = io.StringIO()
        errors = io.StringIO()
        with (
            patch.object(dev_inputs, "BASELINE_BYTE_LIMIT", len(compact.encode("ascii"))),
            patch.object(sys, "argv", ["dev_inputs.py", str(self.root)]),
            contextlib.redirect_stdout(output),
            contextlib.redirect_stderr(errors),
            self.assertRaises(SystemExit) as stopped,
        ):
            dev_inputs.main()
        self.assertEqual(stopped.exception.code, 1)
        self.assertEqual(output.getvalue(), "")
        self.assertIn("baseline limit", errors.getvalue())

    def test_root_manifest_removed_before_scan_does_not_yield_a_snapshot(self):
        original = os.scandir

        def after_manifest_check(directory):
            (self.root / "moon.mod").unlink()
            return original(directory)

        with patch.object(dev_inputs.os, "scandir", side_effect=after_manifest_check):
            with self.assertRaisesRegex(ScanError, "moon.mod disappeared"):
                snapshot(self.root)

    def test_add_delete_and_same_size_replace_change_snapshot(self):
        main = self.write("main.mbt", "first")
        initial = snapshot(self.root)
        before = main.stat()
        replacement = self.write("scratch", "other")
        os.utime(replacement, ns=(before.st_atime_ns, before.st_mtime_ns))
        os.replace(replacement, main)
        self.assertNotEqual(snapshot(self.root), initial)
        self.assertEqual(self.paths(), ["main.mbt", "moon.mod"])
        added = self.write("feature.mbt")
        self.assertEqual(self.paths(), ["feature.mbt", "main.mbt", "moon.mod"])
        added.unlink()
        self.assertEqual(self.paths(), ["main.mbt", "moon.mod"])

    def test_symlinks_special_files_and_other_modules_are_not_inputs(self):
        outside = self.parent / "sibling"
        outside.mkdir()
        (outside / "external.mbt").touch()
        self.write("moon.work", 'members = [".", "../sibling"]\n')
        self.write("nested/moon.mod")
        self.write("nested/other.mbt")
        self.write("nested/moon.pkg.json", "{}")
        (self.root / "elsewhere").symlink_to(outside, target_is_directory=True)
        (self.root / "linked.mbt").symlink_to(outside / "external.mbt")
        (self.root / "moon.pkg.json").symlink_to(outside / "external.mbt")
        (self.root / "loop").symlink_to(self.root, target_is_directory=True)
        os.mkfifo(self.root / "pipe.mbt")
        self.assertEqual(self.paths(), ["moon.mod", "moon.work"])

    def test_legacy_only_package_manifest_reports_migration_before_planning(self):
        self.write("cmd/main.mbt")
        baseline = self.baseline()
        legacy = self.write("cmd/moon.pkg.json", '{"import": []}\n')
        original = legacy.read_bytes()
        failed = self.cli()
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn("cmd/moon.pkg.json", failed.stderr)
        self.assertIn("convert it to moon.pkg", failed.stderr)
        self.assertEqual(legacy.read_bytes(), original)
        self.assert_plan_error(baseline, "convert it to moon.pkg")

    def test_legacy_package_manifest_beside_modern_manifest_is_not_tracked(self):
        self.write("cmd/main.mbt")
        self.write("cmd/moon.pkg")
        legacy = self.write("cmd/moon.pkg.json", '{}\n')
        baseline = self.baseline()
        self.assertEqual(self.paths(), ["cmd/main.mbt", "cmd/moon.pkg", "moon.mod"])
        legacy.write_text('{"import": []}\n', encoding="utf-8")
        unchanged = self.cli(options=("--plan-against", str(baseline)))
        self.assertEqual(unchanged.returncode, 0, unchanged.stderr)
        self.assertFalse(json.loads(unchanged.stdout)["rebuild"])

    def test_missing_manifest_and_symbolic_root_fail_without_output(self):
        outside = self.parent / "not-a-module"
        outside.mkdir()
        missing = self.cli(outside)
        self.assertEqual(missing.returncode, 1)
        self.assertIn("regular moon.mod", missing.stderr)
        self.assertEqual(missing.stdout, "")
        (outside / "moon.mod").symlink_to(self.root / "moon.mod")
        linked_manifest = self.cli(outside)
        self.assertEqual(linked_manifest.returncode, 1)
        self.assertIn("regular moon.mod", linked_manifest.stderr)
        link = self.parent / "project alias"
        link.symlink_to(self.root, target_is_directory=True)
        self.assertEqual(self.cli(link).returncode, 1)

    def test_entry_and_depth_limits_fail_instead_of_returning_partial_results(self):
        self.write("app/deep/main.mbt")
        with self.assertRaisesRegex(ScanError, "1-entry limit"):
            snapshot(self.root, entry_limit=1)
        with self.assertRaisesRegex(ScanError, "1-level limit"):
            snapshot(self.root, depth_limit=1)
        self.assertIn("app/deep/main.mbt", self.paths())


    def baseline(self):
        captured = self.cli()
        self.assertEqual(captured.returncode, 0, captured.stderr)
        path = self.parent / "saved inputs.json"
        path.write_text(captured.stdout, encoding="utf-8")
        return path

    def test_test_aware_plan_detects_tests_and_doctests_without_running_them(self):
        self.write("cmd/main.mbt", "normal source")
        self.write("cmd/main_test.mbt", "first fixture")
        self.write("cmd/main_wbtest.mbt", "white-box fixture")
        self.write("cmd/tutorial.mbt.md", "first example")
        self.write("cmd/README.md", "ordinary notes")
        self.write("_build/generated_test.mbt", "generated")
        build_baseline = self.baseline()
        captured = self.cli(options=("--include-tests",))
        self.assertEqual(captured.returncode, 0, captured.stderr)
        rows = json.loads(captured.stdout)["inputs"]
        self.assertEqual(
            [row["path"] for row in rows],
            ["cmd/main.mbt", "cmd/main_test.mbt", "cmd/main_wbtest.mbt",
             "cmd/tutorial.mbt.md", "moon.mod"],
        )
        baseline = self.parent / "test baseline.json"
        baseline.write_text(captured.stdout, encoding="utf-8")
        options = ("--include-tests", "--plan-against", str(baseline), "--exit-code-on-change")
        unchanged = self.cli(options=options)
        self.assertEqual(unchanged.returncode, 0, unchanged.stderr)
        self.assertFalse(json.loads(unchanged.stdout)["rebuild"])

        self.write("cmd/main_test.mbt", "edited fixture")
        self.write("cmd/tutorial.mbt.md", "edited example")
        self.write("cmd/README.md", "edited notes")
        (self.root / "cmd/main_wbtest.mbt").unlink()
        self.write("cmd/second_test.mbt", "new fixture")
        ordinary = self.cli(options=("--plan-against", str(build_baseline)))
        self.assertEqual(ordinary.returncode, 0, ordinary.stderr)
        self.assertFalse(json.loads(ordinary.stdout)["rebuild"])
        changed = self.cli(options=options)
        self.assertEqual(changed.returncode, 3, changed.stderr)
        self.assertEqual(json.loads(changed.stdout), {
            "rebuild": True,
            "added": ["cmd/second_test.mbt"],
            "changed": ["cmd/main_test.mbt", "cmd/tutorial.mbt.md"],
            "removed": ["cmd/main_wbtest.mbt"],
        })
        self.assertEqual(baseline.read_text(encoding="utf-8"), captured.stdout)

    def test_test_profile_format_counts_against_the_baseline_budget(self):
        self.write('cmd/"山海"_test.mbt')
        inputs = snapshot(self.root, include_tests=True)
        pretty = dev_inputs.encode_snapshot(inputs, include_tests=True)
        compact = json.dumps(json.loads(pretty), separators=(",", ":"))
        self.assertLess(len(compact), len(pretty))
        baseline = self.parent / "compact tests.json"
        with patch.object(dev_inputs, "BASELINE_BYTE_LIMIT", len(compact) + 1):
            encoded = dev_inputs.encode_snapshot(inputs, include_tests=True)
            self.assertEqual(encoded, compact)
            baseline.write_text(encoded + "\n", encoding="utf-8")
            self.assertEqual(dev_inputs.load_baseline(baseline, include_tests=True), inputs)
        with patch.object(dev_inputs, "BASELINE_BYTE_LIMIT", len(compact)):
            with self.assertRaisesRegex(ScanError, "baseline limit"):
                dev_inputs.encode_snapshot(inputs, include_tests=True)

    def test_cli_rejects_comparisons_between_build_and_test_profiles(self):
        build_baseline = self.baseline()
        wrong_build = self.cli(options=("--include-tests", "--plan-against", str(build_baseline)))
        self.assertEqual(wrong_build.returncode, 1)
        self.assertEqual(wrong_build.stdout, "")
        self.assertIn("capture a baseline with --include-tests", wrong_build.stderr)

        captured = self.cli(options=("--include-tests",))
        self.assertEqual(captured.returncode, 0, captured.stderr)
        test_baseline = self.parent / "test baseline.json"
        test_baseline.write_text(captured.stdout, encoding="utf-8")
        self.assert_plan_error(test_baseline, "compare this baseline with --include-tests")

    def test_cli_plan_lists_changes_without_writing_or_running_moon(self):
        self.write("src/main.mbt", "old")
        self.write("src/remove.mbt")
        baseline = self.baseline()
        before = baseline.read_bytes()
        command = ("--plan-against", str(baseline))
        unchanged = self.cli(options=command)
        self.assertEqual(unchanged.returncode, 0, unchanged.stderr)
        self.assertEqual(
            json.loads(unchanged.stdout),
            {"rebuild": False, "added": [], "changed": [], "removed": []},
        )
        self.write("src/main.mbt", "edited")
        self.write("src/z.mbt")
        self.write("src/a.mbt")
        self.write("_build/cache.mbt")
        (self.root / "src/remove.mbt").unlink()
        planned = self.cli(options=command)
        self.assertEqual(planned.returncode, 0, planned.stderr)
        self.assertEqual(
            json.loads(planned.stdout),
            {
                "rebuild": True,
                "added": ["src/a.mbt", "src/z.mbt"],
                "changed": ["src/main.mbt"],
                "removed": ["src/remove.mbt"],
            },
        )
        self.assertEqual(baseline.read_bytes(), before)
        self.assertEqual(self.cli(options=command).stdout, planned.stdout)

    def test_cli_plan_exit_codes_distinguish_changes_from_errors(self):
        baseline = self.baseline()
        options = ("--plan-against", str(baseline))
        checked = (*options, "--exit-code-on-change")
        unchanged = self.cli(options=checked)
        self.assertEqual(unchanged.returncode, 0, unchanged.stderr)
        self.assertFalse(json.loads(unchanged.stdout)["rebuild"])

        self.write("command with spaces.mbt")
        normal = self.cli(options=options)
        changed = self.cli(options=checked)
        self.assertEqual(normal.returncode, 0, normal.stderr)
        self.assertEqual(changed.returncode, 3, changed.stderr)
        self.assertEqual(changed.stderr, "")
        self.assertEqual(changed.stdout, normal.stdout)
        self.assertEqual(json.loads(changed.stdout)["added"], ["command with spaces.mbt"])

        baseline.write_text("not a snapshot", encoding="utf-8")
        failed = self.cli(options=checked)
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn("valid JSON", failed.stderr)

    def test_cli_change_exit_codes_require_a_baseline(self):
        invalid = self.cli(options=("--exit-code-on-change",))
        self.assertEqual(invalid.returncode, 2)
        self.assertEqual(invalid.stdout, "")
        self.assertIn("--exit-code-on-change requires --plan-against", invalid.stderr)

    def assert_plan_error(self, path, message):
        failed = self.cli(options=("--plan-against", str(path)))
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(failed.stdout, "")
        self.assertIn(message, failed.stderr)

    def test_cli_plan_rejects_bad_shape_duplicate_fields_and_paths(self):
        baseline = self.baseline()
        original = json.loads(baseline.read_text(encoding="utf-8"))
        for raw, expected in (
            ("[", "valid JSON"),
            ("{}", "JSON array"),
            (json.dumps([None] * (ENTRY_LIMIT + 1)), "20,000 input records"),
            ('[{"size":' + "9" * 100 + " }]", "oversized integer"),
            ("[]", "moon.mod"),
            (json.dumps(original * 2), "duplicate input path"),
            (json.dumps([{**original[0], "path": "../escape.mbt"}]), "invalid input record"),
            (json.dumps([{**original[0], "size": True}]), "invalid input record"),
            ('[{"path":"moon.mod","path":"other"}]', "duplicate JSON fields"),
        ):
            with self.subTest(expected=expected):
                baseline.write_text(raw, encoding="utf-8")
                self.assert_plan_error(baseline, expected)

    def test_cli_plan_rejects_oversized_and_special_baselines(self):
        baseline = self.baseline()
        alias = self.parent / "linked.json"
        alias.symlink_to(baseline)
        pipe = self.parent / "pipe.json"
        os.mkfifo(pipe)
        self.assert_plan_error(alias, "regular file")
        self.assert_plan_error(pipe, "regular file")
        with baseline.open("wb") as output:
            output.truncate(BASELINE_BYTE_LIMIT + 1)
        self.assert_plan_error(baseline, "16 MiB limit")

if __name__ == "__main__":
    unittest.main()
