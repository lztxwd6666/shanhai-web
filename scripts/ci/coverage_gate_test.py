"""Tests for the native coverage CI gate."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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


if __name__ == "__main__":
    unittest.main()
