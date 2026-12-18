#!/usr/bin/env python3
"""Enforce scoped absolute MoonBit coverage-point and denominator floors."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path, PurePosixPath

POLICY = Path(__file__).with_name("coverage-absolute.txt")
SUMMARY_ROW = re.compile(r"([\w./-]+\.mbt): (\d+)/(\d+)", re.ASCII)


def read_policy(text: str) -> dict[str, tuple[int, int]]:
    floors = {}
    for number, line in enumerate(text.splitlines(), 1):
        row = line.strip()
        if not row or row.startswith("#"):
            continue
        match = re.fullmatch(r"([\w-]+(?:/[\w-]+)*) ([0-9]+) ([0-9]+)", row, re.ASCII)
        if match is None:
            raise ValueError(f"policy row {number}: expected package min_percent min_points")
        package, percent_text, points_text = match.groups()
        percent, points = int(percent_text), int(points_text)
        if package in floors:
            raise ValueError(f"duplicate policy package: {package}")
        if not 1 <= percent <= 100 or points < 1:
            raise ValueError(f"invalid floors for {package}: {percent}% and {points} points")
        floors[package] = (percent, points)
    if not floors:
        raise ValueError("policy has no package floors")
    return floors


def read_points(
    text: str, packages: dict[str, tuple[int, int]],
) -> dict[str, tuple[int, int]]:
    totals = dict.fromkeys(packages, (0, 0))
    seen = set()
    report_total = None
    complete_hit = complete_points = 0
    for line in text.splitlines():
        row = line.strip()
        if not row:
            continue
        summary = re.fullmatch(r"Total: (\d+)/(\d+)", row, re.ASCII)
        if summary is not None and report_total is None:
            report_total = tuple(map(int, summary.groups()))
            continue
        match = SUMMARY_ROW.fullmatch(row)
        if match is None or report_total is not None:
            raise ValueError(f"unexpected full summary row: {row!r}")
        name, hit_text, total_text = match.groups()
        path = PurePosixPath(name)
        if path.is_absolute() or ".." in path.parts:
            raise ValueError(f"expected repository-relative coverage path: {path}")
        if path in seen:
            raise ValueError(f"duplicate coverage file: {path}")
        seen.add(path)
        hit, total = int(hit_text), int(total_text)
        if hit > total:
            raise ValueError(f"covered points exceed total for {path}: {hit}/{total}")
        complete_hit += hit
        complete_points += total
        package = path.parent.as_posix()
        if package in packages:
            past_hit, past_total = totals[package]
            totals[package] = (past_hit + hit, past_total + total)
    if not complete_points or report_total != (complete_hit, complete_points):
        raise ValueError("coverage rows do not reconcile with Total; use -f full_summary")
    return totals


def check(report: str, policy: str) -> int:
    floors = read_policy(policy)
    totals = read_points(report, floors)
    passed = True
    for package, (min_percent, min_points) in floors.items():
        hit, total = totals[package]
        status = f"{package}: {hit}/{total} instrumented points"
        if total < min_points:
            print(f"FAIL {status}; need at least {min_points} points", file=sys.stderr)
            passed = False
            continue
        status += f" ({100 * hit / total:.2f}%; floor {min_percent}%)"
        # Evaluate exact integers, not the rounded display percentage.
        if 100 * hit < min_percent * total:
            print(f"FAIL {status}", file=sys.stderr)
            passed = False
        else:
            print(f"PASS {status}")
    return 0 if passed else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="MoonBit full_summary coverage report")
    args = parser.parse_args()
    try:
        return check(
            args.report.read_text(encoding="utf-8"),
            POLICY.read_text(encoding="utf-8"),
        )
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    sys.exit(main())
