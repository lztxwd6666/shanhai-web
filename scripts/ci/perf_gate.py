#!/usr/bin/env python3
"""Regression gate for the in-process codec/router micro-benchmarks.

The gate compares cases *within one measured run* using ratio bounds, not a
single absolute latency: a slower CI host scales every case together. It runs
``scripts/bench_harness`` several times, keeps the minimum ns/op per case
(minimum removes scheduler noise), requires every expected case and scaling
row to be present and resolved, and then checks generous structural ratios
(static routing cheaper than dynamic, the 24-route resolver near one dynamic
match, O(1) ``App::resolve`` plateau across route counts, linear legacy scan
growth). These invariants catch algorithmic or allocation regressions while
staying stable on shared runners.

Usage:
    python3 scripts/ci/perf_gate.py                 # run the release harness
    python3 scripts/ci/perf_gate.py report1 ...     # evaluate saved reports
"""

from __future__ import annotations

import argparse
import os
import platform
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HARNESS = ["moon", "run", "scripts/bench_harness", "--target", "native", "--release"]
ROUTE_COUNTS = (10, 100, 500, 2000)
MICRO_CASES = (
    "http.parse_head",
    "http.header_lookup",
    "http.chunked_decode",
    "router.match_dynamic",
    "router.match_static",
    "http.format_date",
    "web.resolve_dynamic_24_routes",
)
MICRO = re.compile(r"^([\w.]+): (\d+) ns/op\s+\((\d+) ops/s\)$")
UNRESOLVED = re.compile(r"^([\w.]+): unresolved timing")
SCALING = re.compile(r"^routes=(\d+): old=(\d+) new=(\d+) ratio=(\S+)$")
RESOLVE = re.compile(r"^routes=(\d+): app\.resolve=(\d+)ns$")
# (name, left, right, factor, rationale): left <= factor * right
RATIO_CHECKS = (
    ("http.header_lookup <= http.parse_head", "http.header_lookup", "http.parse_head", 1.0,
     "header lookup must stay cheaper than a full request-head parse"),
    ("http.chunked_decode <= http.parse_head", "http.chunked_decode", "http.parse_head", 1.0,
     "a small chunked body must decode faster than a request head parses"),
    ("http.format_date <= http.parse_head", "http.format_date", "http.parse_head", 1.0,
     "date formatting must stay cheaper than request-head parsing"),
    ("router.match_static <= router.match_dynamic", "router.match_static", "router.match_dynamic", 1.0,
     "the static route fast path must beat the dynamic matcher"),
    ("web.resolve_dynamic_24_routes <= 25 * router.match_dynamic",
     "web.resolve_dynamic_24_routes", "router.match_dynamic", 25.0,
     "resolving a 24-route app must stay near one dynamic match"),
)


class GateError(ValueError):
    """A benchmark report is missing, malformed, or unresolved."""


def parse_report(text: str) -> dict[str, int]:
    """Extract the latest value per case from one harness output."""
    values: dict[str, int] = {}
    unresolved: list[str] = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        match = UNRESOLVED.match(line)
        if match:
            unresolved.append(match.group(1))
            continue
        match = MICRO.match(line)
        if match:
            label, ns, _ = match.groups()
            values[label] = int(ns)
            continue
        match = SCALING.match(line)
        if match:
            count, old, new, _ = match.groups()
            values[f"scale.new[{count}]"] = int(new)
            values[f"scale.old[{count}]"] = int(old)
            continue
        match = RESOLVE.match(line)
        if match:
            count, ns = match.groups()
            values[f"app.resolve[{count}]"] = int(ns)
    if unresolved:
        raise GateError(f"unresolved benchmark cases: {', '.join(sorted(set(unresolved)))}")
    if not values:
        raise GateError("report contained no benchmark measurements")
    return values


def required_keys() -> list[str]:
    keys = list(MICRO_CASES)
    for count in ROUTE_COUNTS:
        keys.append(f"scale.new[{count}]")
        keys.append(f"app.resolve[{count}]")
    return keys


def merge_samples(reports: list[dict[str, int]]) -> dict[str, int]:
    """Minimum per case across samples, requiring every sample to be complete."""
    if not reports:
        raise GateError("no benchmark samples")
    missing = []
    for index, report in enumerate(reports, 1):
        for key in required_keys():
            if key not in report:
                missing.append(f"sample {index}: {key}")
    if missing:
        raise GateError("missing benchmark cases: " + ", ".join(missing))
    merged = {}
    for key in required_keys():
        value = min(report[key] for report in reports)
        if value <= 0:
            raise GateError(f"nonpositive measurement for {key}: {value}")
        merged[key] = value
    return merged


def evaluate(values: dict[str, int]) -> list[tuple[str, bool, str]]:
    """Return (description, passed, detail) rows for every structural check."""
    checks: list[tuple[str, bool, str]] = []
    for label, left, right, factor, rationale in RATIO_CHECKS:
        lhs, rhs = values[left], values[right]
        passed = lhs <= factor * rhs
        checks.append((
            label,
            passed,
            f"{lhs} <= {factor:g} * {rhs} (ratio {lhs / rhs:.2f}x; {rationale})",
        ))
    resolve = [values[f"app.resolve[{count}]"] for count in ROUTE_COUNTS]
    low, high = min(resolve), max(resolve)
    checks.append((
        "app.resolve plateau: max <= 5 * min across route counts",
        high <= 5 * low,
        f"{high} <= 5 * {low} (ratio {high / low:.2f}x; App::resolve must stay O(1))",
    ))
    first = values[f"app.resolve[{ROUTE_COUNTS[0]}]"]
    last = values[f"app.resolve[{ROUTE_COUNTS[-1]}]"]
    checks.append((
        f"app.resolve[{ROUTE_COUNTS[-1]}] <= 5 * app.resolve[{ROUTE_COUNTS[0]}]",
        last <= 5 * first,
        f"{last} <= 5 * {first} (ratio {last / first:.2f}x)",
    ))
    first_scan = values[f"scale.new[{ROUTE_COUNTS[0]}]"]
    last_scan = values[f"scale.new[{ROUTE_COUNTS[-1]}]"]
    checks.append((
        f"scale.new[{ROUTE_COUNTS[-1]}] <= 300 * scale.new[{ROUTE_COUNTS[0]}]",
        last_scan <= 300 * first_scan,
        f"{last_scan} <= 300 * {first_scan} (ratio {last_scan / first_scan:.2f}x; linear growth bound)",
    ))
    return checks


def run_harness(samples: int) -> list[dict[str, int]]:
    reports = []
    for index in range(1, samples + 1):
        try:
            result = subprocess.run(
                HARNESS, cwd=ROOT, capture_output=True, text=True, timeout=300,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise GateError(f"harness sample {index} failed to run: {error}") from error
        if result.returncode:
            detail = (result.stderr or result.stdout).strip()
            raise GateError(f"harness sample {index} exited {result.returncode}: {detail}")
        print(f"--- sample {index}/{samples} output ---")
        print(result.stdout.rstrip())
        reports.append(parse_report(result.stdout))
    return reports


def environment_lines() -> list[str]:
    try:
        moon = subprocess.check_output(["moon", "version"], text=True, timeout=30).strip()
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired):
        moon = "unavailable"
    return [
        f"perf gate command: {' '.join(HARNESS)}",
        f"perf gate environment: {moon}; {platform.platform()}; "
        f"machine={platform.machine()}; cpus={os.cpu_count() or 'unknown'}; "
        f"python={platform.python_version()}",
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=3, help="harness runs to take minima from")
    parser.add_argument(
        "reports", nargs="*", type=Path,
        help="saved harness outputs to evaluate instead of running the harness",
    )
    args = parser.parse_args()
    try:
        if args.reports:
            reports = [parse_report(path.read_text(encoding="utf-8")) for path in args.reports]
            report_lines = [f"perf gate source: {len(args.reports)} saved report(s)"]
        else:
            if args.samples < 1:
                parser.error("--samples must be positive")
            reports = run_harness(args.samples)
            report_lines = environment_lines() + [f"perf gate samples: {args.samples}"]
        values = merge_samples(reports)
        checks = evaluate(values)
    except (GateError, OSError) as error:
        print(f"perf gate: FAILED: {error}", file=sys.stderr)
        return 1
    print("\n=== perf gate report ===")
    for line in report_lines:
        print(line)
    for key in required_keys():
        print(f"metric {key}: {values[key]} ns/op")
    failed = []
    for description, passed, detail in checks:
        print(f"{'PASS' if passed else 'FAIL'} {description}: {detail}")
        if not passed:
            failed.append(description)
    if failed:
        print(f"perf gate: FAILED ({len(failed)} check(s))", file=sys.stderr)
        return 1
    print("perf gate: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
