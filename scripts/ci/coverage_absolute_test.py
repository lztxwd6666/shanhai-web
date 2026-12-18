"""Absolute coverage floor tests, using the workflow's real CLI entry point."""

import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class CoverageAbsoluteTest(unittest.TestCase):
    def run_gate(self, http="http/source.mbt: 1275/1593\n", *, policy=None, total=None):
        setup = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gate = root / "coverage_absolute.py"
            gate.write_text((setup / gate.name).read_text())
            floors = root / "coverage-absolute.txt"
            floors.write_text(
                (setup / floors.name).read_text() if policy is None else policy
            )
            report = root / "coverage.txt"
            rows = (
                http + "router/a.mbt: 166/207\nrouter/b.mbt: 1/1\n"
                "validation/rules.mbt: 227/283\nweb/app.mbt: 1112/1390\n"
                "another/unused.mbt: 0/1\n"
            )
            if total is None:
                pairs = re.findall(r": (\d+)/(\d+)\n", rows)
                total = f"Total: {sum(int(h) for h, _ in pairs)}/{sum(int(t) for _, t in pairs)}"
            report.write_text(rows + total + "\n")
            return subprocess.run(
                [sys.executable, str(gate), str(report)], text=True, capture_output=True,
            )

    def test_at_threshold_passes_and_reports_counts(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS web: 1112/1390 instrumented points (80.00%; floor 80%)", result.stdout)
        self.assertIn("PASS router: 167/208 instrumented points", result.stdout)

    def test_below_threshold_fails_even_when_display_rounds_up(self):
        result = self.run_gate("http/source.mbt: 80000/100001\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL http: 80000/100001 instrumented points (80.00%; floor 80%)", result.stderr)

    def test_missing_zero_and_reduced_denominator_fail(self):
        for row in ("", "http/source.mbt: 0/0\n", "http/source.mbt: 1592/1592\n"):
            with self.subTest(row=row):
                result = self.run_gate(row)
                self.assertEqual(result.returncode, 1)
                self.assertIn("need at least 1593 points", result.stderr)

    def test_child_package_cannot_pad_parent_denominator(self):
        result = self.run_gate("http/internal/source.mbt: 1593/1593\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL http: 0/0", result.stderr)

    def test_duplicate_file_and_impossible_counts_fail_closed(self):
        for row, error in (
            ("http/source.mbt: 800/900\nhttp/./source.mbt: 800/900\n", "duplicate coverage file"),
            ("http/source.mbt: 1594/1593\n", "covered points exceed total"),
        ):
            with self.subTest(row=row):
                result = self.run_gate(row)
                self.assertEqual(result.returncode, 2)
                self.assertIn(error, result.stderr)

    def test_improving_a_file_to_full_coverage_preserves_denominator(self):
        for hit in (1580, 1593):
            with self.subTest(hit=hit):
                result = self.run_gate(f"http/source.mbt: {hit}/1593\n")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"PASS http: {hit}/1593", result.stdout)

    def test_selective_summary_cannot_omit_full_rows(self):
        # The tool's filtered summary would omit router/b.mbt (1/1).
        result = self.run_gate(total="Total: 3000/3500")
        self.assertEqual(result.returncode, 2)
        self.assertIn("do not reconcile with Total", result.stderr)

    def test_bad_or_empty_policy_fails_closed(self):
        for policy in ("", "http 101 1524\n", "http 80 0\n", "http 80 1524\nhttp 80 1\n"):
            with self.subTest(policy=policy):
                self.assertEqual(self.run_gate(policy=policy).returncode, 2)


if __name__ == "__main__":
    unittest.main()
