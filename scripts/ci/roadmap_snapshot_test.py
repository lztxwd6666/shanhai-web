"""Tests for the deterministic ROADMAP status snapshot checker."""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from roadmap_snapshot import ROOT, compute, parse_snapshot, render

SCRIPT = Path(__file__).with_name("roadmap_snapshot.py")


def roadmap_text(values: dict[str, int], test_count: int = 123) -> str:
    codebase, verify = render(values, test_count)
    return (
        "# Roadmap\n\n## Status snapshot\n\n| Signal | Current state |\n|---|---|\n"
        f"{codebase}\n{verify}\n| Other | untouched |\n"
    )


class RoadmapSnapshotTest(unittest.TestCase):
    def make_tree(self, root: Path) -> dict[str, int]:
        (root / "pkg").mkdir()
        (root / "pkg" / "moon.pkg").write_text("", encoding="utf-8")
        (root / "pkg" / "code.mbt").write_text("line1\nline2\n", encoding="utf-8")
        (root / "pkg" / "code_test.mbt").write_text("test\n", encoding="utf-8")
        (root / "testkit").mkdir()
        (root / "testkit" / "testkit.mbt").write_text("pub fn helper() {}\n", encoding="utf-8")
        (root / "testkit" / "moon.pkg").write_text("", encoding="utf-8")
        (root / "testkit" / "pkg.generated.mbti").write_text(
            "pub fn helper() -> Unit\n"
            "pub(all) struct Row { a : Int }\n"
            "pub impl Show for Row with to_string\n"
            "pub async fn send() -> Unit\n"
            "not a pub line\n",
            encoding="utf-8",
        )
        (root / "pkg" / "other_wbtest.mbt").write_text("test\n", encoding="utf-8")
        (root / "_build").mkdir()
        (root / "_build" / "moon.pkg").write_text("", encoding="utf-8")
        (root / "_build" / "ignored.mbt").write_text("ignored\n", encoding="utf-8")
        (root / "docs").mkdir()
        return compute(root)

    def test_compute_counts_declarations_and_ignores_build_output(self):
        with tempfile.TemporaryDirectory() as directory:
            values = self.make_tree(Path(directory))
        self.assertEqual(values["packages"], 2)
        self.assertEqual(values["test_files"], 2)
        # code.mbt (2) + testkit/testkit.mbt (1): testkit is a library file.
        self.assertEqual(values["non_test_lines"], 3)
        self.assertEqual(values["lines_k"], 0)
        # pub fn, pub(all) struct, pub async fn; pub impl excluded.
        self.assertEqual(values["pub_symbols"], 3)

    def test_parse_render_round_trip_and_unrelated_rows_untouched(self):
        values = {
            "packages": 69, "lines_k": 57, "pub_symbols": 1650, "test_files": 601,
        }
        text = roadmap_text(values, 2395)
        self.assertEqual(
            parse_snapshot(text),
            {**values, "test_count": 2395},
        )
        codebase, verify = render(values, 2395)
        self.assertIn("69 packages, ~57k non-test MoonBit lines, 1,650 `pub` symbols", codebase)
        self.assertIn("2,395 tests on native; 601 test files", verify)

    def test_check_current_repository_passes_and_tampering_fails(self):
        passed = subprocess.run(
            [sys.executable, str(SCRIPT), "--check"],
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(passed.returncode, 0, passed.stderr)
        self.assertIn("roadmap snapshot: ok", passed.stdout)
        self.assertIn("current: packages=", passed.stdout)
        self.assertIn("note: test count", passed.stdout)
        with tempfile.TemporaryDirectory() as directory:
            tampered = Path(directory) / "ROADMAP.md"
            shutil.copyfile(ROOT / "docs" / "ROADMAP.md", tampered)
            text = tampered.read_text(encoding="utf-8")
            values = parse_snapshot(text)
            broken = text.replace(
                f"{values['pub_symbols']:,} `pub` symbols",
                f"{values['pub_symbols'] + 1:,} `pub` symbols",
            )
            tampered.write_text(broken, encoding="utf-8")
            failed = subprocess.run(
                [sys.executable, str(SCRIPT), "--check", "--roadmap", str(tampered)],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(failed.returncode, 1)
            self.assertIn("pub_symbols", failed.stderr)
            self.assertIn("FAILED", failed.stderr)

    def test_write_updates_only_snapshot_rows_and_requires_test_count(self):
        values = {
            "packages": 2, "lines_k": 0, "pub_symbols": 3, "test_files": 2,
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            computed = self.make_tree(root)
            self.assertEqual({k: computed[k] for k in values}, values)
            roadmap = root / "docs" / "ROADMAP.md"
            roadmap.write_text(roadmap_text({**values, "packages": 99}, 123), encoding="utf-8")
            written = subprocess.run(
                [sys.executable, str(SCRIPT), "--write", "--root", str(root)],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(written.returncode, 0, written.stderr)
            text = roadmap.read_text(encoding="utf-8")
            self.assertIn("2 packages, ~0k non-test MoonBit lines, 3 `pub` symbols", text)
            self.assertIn("123 tests on native; 2 test files", text)
            self.assertIn("| Other | untouched |", text)
            refreshed = subprocess.run(
                [
                    sys.executable, str(SCRIPT), "--write", "--root", str(root),
                    "--test-count", "456",
                ],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(refreshed.returncode, 0, refreshed.stderr)
            self.assertIn("456 tests on native", roadmap.read_text(encoding="utf-8"))
            verified = subprocess.run(
                [
                    sys.executable, str(SCRIPT), "--check", "--root", str(root),
                    "--test-count", "456",
                ],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(verified.returncode, 0, verified.stderr)
            mismatch = subprocess.run(
                [
                    sys.executable, str(SCRIPT), "--check", "--root", str(root),
                    "--test-count", "457",
                ],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(mismatch.returncode, 1)
            self.assertIn("test_count", mismatch.stderr)

    def test_missing_snapshot_rows_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_tree(root)
            roadmap = root / "docs" / "ROADMAP.md"
            roadmap.write_text("# Roadmap\n\nNo snapshot here.\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "--check", "--root", str(root)],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("snapshot row missing field", result.stderr)
            write = subprocess.run(
                [
                    sys.executable, str(SCRIPT), "--write", "--root", str(root),
                    "--test-count", "1",
                ],
                text=True, capture_output=True, check=False,
            )
            self.assertEqual(write.returncode, 1)
            self.assertIn("could not find the snapshot rows", write.stderr)


if __name__ == "__main__":
    unittest.main()
