"""Tests for the native coverage CI gate."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from shutil import copyfile

from coverage_gate import roll_up


class CoverageGateTest(unittest.TestCase):
    def test_sums_matching_package_paths_without_reading_other_output(self):
        self.assertEqual(
            roll_up('log line\nweb/a.mbt: 12/15\nweb/b.mbt: 4/8\n'
                    'db/postgres/conn.mbt: 5/10\n'),
            {"web": (16, 23), "db/postgres": (5, 10)},
        )

    def test_rejects_impossible_counts(self):
        with self.assertRaisesRegex(ValueError, "exceeds its line count"):
            roll_up("web/a.mbt: 16/15\n")

    def test_empty_or_unrecognized_report_is_not_a_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / "coverage.txt"
            report.write_text("instrumentation produced no data\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, str(Path(__file__).with_name("coverage_gate.py")), str(report)],
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("no instrumented lines", result.stderr)

    def test_partial_refresh_keeps_unmeasured_package_thresholds(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gate = root / "coverage_gate.py"
            copyfile(Path(__file__).with_name(gate.name), gate)
            baseline = root / "coverage-baseline.txt"
            baseline.write_text("http 85.25\nrouter 77.7\nweb 81.9\n", encoding="utf-8")
            report = root / "coverage.txt"
            report.write_text("router/pattern.mbt: 80/100\nweb/app.mbt: 0/0\n", encoding="utf-8")
            command = [sys.executable, str(gate), str(report)]
            subprocess.run(command + ["--write-baseline"], capture_output=True, check=True)
            rows = baseline.read_text(encoding="utf-8").splitlines()
            self.assertEqual(rows[-3:], ["http 85.25", "router 80.0", "web 81.9"])

            report.write_text("http/parse.mbt: 84/100\n", encoding="utf-8")
            result = subprocess.run(command, capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1)
            self.assertIn("coverage regressions", result.stderr)
            self.assertIn("http", result.stderr)

    def test_summary_labels_only_its_reported_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gate = root / "coverage_gate.py"
            copyfile(Path(__file__).with_name(gate.name), gate)
            baseline = root / "coverage-baseline.txt"
            original = b"http 85\nrouter 80\n"
            baseline.write_bytes(original)
            report = root / "coverage.txt"
            report.write_text("http/parse.mbt: 90/100\nweb/app.mbt: 5/10\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, str(gate), str(report)], capture_output=True, text=True, check=True,
            )
            self.assertIn("reported files: 95/110 instrumented points", result.stdout)
            self.assertIn("below 80% in reported files (1):", result.stdout)
            self.assertIn("web has no baseline; reported 50.0% (not written)", result.stdout)
            self.assertIn("no reported package regressed", result.stdout)
            self.assertNotIn("router", result.stdout + result.stderr)
            self.assertEqual(baseline.read_bytes(), original)

    def test_full_refresh_still_updates_and_creates_baseline(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gate = root / "coverage_gate.py"
            copyfile(Path(__file__).with_name(gate.name), gate)
            baseline = root / "coverage-baseline.txt"
            report = root / "coverage.txt"
            report.write_text("router/pattern.mbt: 8/9\nhttp/parse.mbt: 9/10\n", encoding="utf-8")
            command = [sys.executable, str(gate), str(report), "--write-baseline"]

            # A first report can create the table; a later full report refreshes it.
            subprocess.run(command, capture_output=True, check=True)
            self.assertTrue(baseline.read_text(encoding="utf-8").endswith("http 90.0\nrouter 88.9\n"))
            report.write_text("http/parse.mbt: 10/10\nrouter/pattern.mbt: 9/9\n", encoding="utf-8")
            subprocess.run(command, capture_output=True, check=True)
            self.assertTrue(baseline.read_text(encoding="utf-8").endswith("http 100.0\nrouter 100.0\n"))


if __name__ == "__main__":
    unittest.main()
