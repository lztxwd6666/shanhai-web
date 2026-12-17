"""Offline fixtures for the one-shot developer input scanner."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from dev_inputs import ScanError, snapshot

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

    def cli(self, root=None):
        return subprocess.run(
            [sys.executable, "-B", str(TOOL), str(root or self.root)],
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
        (self.root / "elsewhere").symlink_to(outside, target_is_directory=True)
        (self.root / "linked.mbt").symlink_to(outside / "external.mbt")
        (self.root / "loop").symlink_to(self.root, target_is_directory=True)
        os.mkfifo(self.root / "pipe.mbt")
        self.assertEqual(self.paths(), ["moon.mod", "moon.work"])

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


if __name__ == "__main__":
    unittest.main()
