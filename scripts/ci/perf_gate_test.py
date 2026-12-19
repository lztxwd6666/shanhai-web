"""Unit tests for the ratio-based performance regression gate."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from perf_gate import GateError, evaluate, merge_samples, parse_report


def sample(
    *,
    parse_head=8000,
    header_lookup=2000,
    chunked=500,
    match_dynamic=220,
    match_static=30,
    format_date=520,
    resolve_dynamic=740,
    scan=(280, 790, 3400, 15000),
    resolve=(700, 740, 650, 680),
) -> str:
    lines = ["== shanhai benchmarks ==", "-- resolver scaling (min of 3 runs, ns/op) --"]
    for count, value in zip((10, 100, 500, 2000), scan):
        lines.append(f"routes={count}: old={value * 10} new={value} ratio=10x")
    lines.append("-- app.resolve vs linear scan (min of 3 runs, ns/op) --")
    for count, value in zip((10, 100, 500, 2000), resolve):
        lines.append(f"routes={count}: app.resolve={value}ns")
    for label, value in (
        ("http.parse_head", parse_head),
        ("http.header_lookup", header_lookup),
        ("http.chunked_decode", chunked),
        ("router.match_dynamic", match_dynamic),
        ("router.match_static", match_static),
        ("http.format_date", format_date),
        ("web.resolve_dynamic_24_routes", resolve_dynamic),
    ):
        lines.append(f"{label}: {value} ns/op  ({1000000000 // value} ops/s)")
    return "\n".join(lines) + "\n"


class PerfGateTest(unittest.TestCase):
    def run_gate(self, *reports: str):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for index, report in enumerate(reports):
                path = Path(directory) / f"report-{index}.txt"
                path.write_text(report, encoding="utf-8")
                paths.append(str(path))
            return subprocess.run(
                [sys.executable, str(Path(__file__).with_name("perf_gate.py")), *paths],
                text=True, capture_output=True, check=False,
            )

    def test_healthy_samples_pass_and_report_metrics(self):
        result = self.run_gate(sample(), sample(parse_head=9000, resolve=(800, 760, 700, 690)))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("perf gate: PASS", result.stdout)
        self.assertIn("metric http.parse_head: 8000 ns/op", result.stdout)
        self.assertIn("metric app.resolve[2000]: 680 ns/op", result.stdout)
        self.assertIn("PASS http.header_lookup <= http.parse_head", result.stdout)

    def test_minimum_across_samples_ignores_noisy_high_sample(self):
        clean = parse_report(sample())
        noisy = parse_report(sample(parse_head=800000, header_lookup=400000))
        merged = merge_samples([clean, noisy])
        self.assertEqual(merged["http.parse_head"], 8000)
        self.assertEqual(merged["http.header_lookup"], 2000)
        self.assertTrue(all(passed for _, passed, _ in evaluate(merged)))

    def test_ratio_regression_fails_with_nonzero_exit(self):
        for description, report in (
            ("header lookup slower than parse", sample(header_lookup=12000)),
            ("static slower than dynamic", sample(match_static=400)),
            ("resolver beyond dynamic budget", sample(resolve_dynamic=9000)),
            (
                "app.resolve grows with route count",
                sample(resolve=(700, 740, 3500, 9000)),
            ),
            (
                "resolver scan becomes superlinear",
                sample(scan=(280, 790, 3400, 200000)),
            ),
        ):
            with self.subTest(description=description):
                result = self.run_gate(report, report)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("FAIL", result.stdout)
                self.assertIn("perf gate: FAILED", result.stderr)

    def test_missing_unresolved_and_empty_reports_fail_closed(self):
        with self.assertRaisesRegex(GateError, "unresolved benchmark cases"):
            parse_report("http.parse_head: unresolved timing for 20000 ops\n")
        with self.assertRaisesRegex(GateError, "no benchmark measurements"):
            parse_report("nothing useful\n")
        missing = sample().replace("router.match_static: 30 ns/op  (33333333 ops/s)\n", "")
        result = self.run_gate(missing)
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing benchmark cases", result.stderr)
        incomplete = sample().replace("routes=2000: app.resolve=680ns\n", "")
        result = self.run_gate(incomplete)
        self.assertEqual(result.returncode, 1)
        self.assertIn("app.resolve[2000]", result.stderr)

    def test_single_sample_report_can_pass_but_requires_all_cases(self):
        result = self.run_gate(sample())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("saved report", result.stdout)

    def test_nonpositive_measurement_fails(self):
        with self.assertRaisesRegex(GateError, "nonpositive"):
            merge_samples([{**parse_report(sample()), "http.parse_head": 0}])


if __name__ == "__main__":
    unittest.main()
