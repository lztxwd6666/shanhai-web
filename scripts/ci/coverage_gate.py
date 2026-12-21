#!/usr/bin/env python3
"""Fail when package coverage drops below its recorded baseline.

`moon coverage report -f full_summary` reports every instrumented file as
`<path>: hit/total`. The plain `summary` format omits fully covered files: a
file that reaches 100% would disappear from its package roll-up and can
artificially lower the package percentage when a previously partial file is
fully covered. Feed this script the full report instead. An absent package is
not evaluated. The baseline uses the same report format. This script rolls up
the files per package, compares each against `coverage-baseline.txt`, and
exits nonzero on a regression.

Why a regression gate and not a flat 80%: several packages are mostly bindings
to a library or a server that CI does not provision (`quic` is `dlopen`'d
libquiche, `db/mysql` needs a live server for most paths, `server/tls` needs
libssl behaviour that a unit test cannot reach). A flat threshold would either
stay permanently red or be ignored, and an ignored gate is worse than none.
A regression gate is enforceable today and still catches the real risk: a
change that adds untested code.

Usage:
    moon test --target native --enable-coverage
    moon coverage report -f full_summary > coverage-full.txt
    python3 scripts/ci/coverage_gate.py coverage-full.txt

    # refresh the baseline after an intentional coverage increase
    python3 scripts/ci/coverage_gate.py coverage-full.txt --write-baseline
"""

from __future__ import annotations

import argparse
import collections
import os
import re
import sys
from pathlib import Path

BASELINE = Path(__file__).resolve().parent / "coverage-baseline.txt"

# Packages whose baseline can only be reached with a live service. The value
# is the environment variable that says the service is available; when it is
# unset the package is skipped instead of reported as a regression. These are
# the same variables the `live` CI job already exports.
ENV_REQUIRED = {
    "redis": "SHANHAI_TEST_REDIS",
    "cache": "SHANHAI_TEST_REDIS",
    "storage": "SHANHAI_S3_ENDPOINT",
    "db/postgres": "SHANHAI_PG_HOST",
    "db/mysql": "SHANHAI_MYSQL_HOST",
    "quic": "SHANHAI_QUICHE_LIB",
}
LINE = re.compile(r"^([\w./-]+\.mbt): (\d+)/(\d+)$")

# Nested directories that name a package of their own. Everywhere else the
# first path component is the package.
NESTED = {"db", "server", "util", "scripts", "examples"}

# A package may not fall by more than this many percentage points. Line counts
# move by a few lines on any edit, so an exact match would flake.
TOLERANCE = 0.5


def package_of(path: str) -> str:
    parts = path.split("/")
    if parts[0] in NESTED and len(parts) > 2:
        return parts[0] + "/" + parts[1]
    return parts[0]


def roll_up(text: str) -> dict[str, tuple[int, int]]:
    hit: collections.Counter[str] = collections.Counter()
    total: collections.Counter[str] = collections.Counter()
    for line in text.splitlines():
        match = LINE.match(line.strip())
        if not match:
            continue
        path, covered, lines = match.groups()
        covered, lines = int(covered), int(lines)
        if covered > lines:
            raise ValueError(f"coverage for {path} exceeds its line count")
        package = package_of(path)
        hit[package] += covered
        total[package] += lines
    return {p: (hit[p], total[p]) for p in total}


def read_baseline_rows(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text().splitlines():
        parts = line.split()
        if len(parts) == 2 and not line.startswith("#"):
            out[parts[0]] = parts[1]
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("report", type=Path, help="output of `moon coverage analyze`")
    parser.add_argument("--write-baseline", action="store_true")
    parser.add_argument("--tolerance", type=float, default=TOLERANCE)
    args = parser.parse_args()

    try:
        packages = roll_up(args.report.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError) as error:
        parser.error(f"cannot read coverage report: {error}")
    if not any(total for _, total in packages.values()):
        parser.error("coverage report contains no instrumented lines")

    if args.write_baseline:
        # A focused report may omit packages. Retain their thresholds without
        # reformatting them; only rows with instrumented lines are refreshed.
        try:
            thresholds = read_baseline_rows(BASELINE)
        except FileNotFoundError:
            thresholds = {}
        thresholds.update({
            pkg: f"{100 * hit / total:.1f}"
            for pkg, (hit, total) in packages.items()
            if total > 0
        })
        rows = [f"{pkg} {pct}" for pkg, pct in sorted(thresholds.items())]
        BASELINE.write_text(
            "# Per-package line coverage baselines, as percentages.\n"
            "# Regenerate with: python3 scripts/ci/coverage_gate.py report --write-baseline\n"
            + "\n".join(rows)
            + "\n"
        )
        print(f"wrote {BASELINE} ({len(rows)} packages)")
        return 0

    baseline = {pkg: float(pct) for pkg, pct in read_baseline_rows(BASELINE).items()}
    regressions: list[str] = []
    below_target: list[str] = []
    skipped: list[str] = []

    for pkg in sorted(packages):
        hit, total = packages[pkg]
        if total == 0:
            continue
        pct = 100 * hit / total
        if pct < 80:
            below_target.append(f"  {pkg:24s} {pct:5.1f}%")
        if pkg not in baseline:
            # Reporting is read-only unless --write-baseline is requested.
            print(f"note: {pkg} has no baseline; reported {pct:.1f}% (not written)")
            continue
        # A package whose baseline was recorded on a host with a live service
        # (Redis, MinIO, PostgreSQL, MariaDB) cannot reach that number on a
        # bare CI runner. Enforcing it there reports a regression that is
        # really a missing service, which is exactly what made this gate red.
        # Such packages declare their requirement in ENV_REQUIRED; when
        # the variable is unset the package is skipped and the reason printed.
        env_var = ENV_REQUIRED.get(pkg)
        if env_var and not os.environ.get(env_var):
            skipped.append(f"  {pkg:24s} needs {env_var}")
            continue
        drop = baseline[pkg] - pct
        if drop > args.tolerance:
            regressions.append(
                f"  {pkg:24s} {baseline[pkg]:5.1f}% -> {pct:5.1f}%  (-{drop:.1f})"
            )

    hits = sum(h for h, _ in packages.values())
    points = sum(t for _, t in packages.values())
    print(f"reported files: {hits}/{points} instrumented points")
    if below_target:
        # Informational: the packages a change should aim to raise, not a gate.
        print(f"below 80% in reported files ({len(below_target)}):")
        print("\n".join(below_target))
    if skipped:
        print(f"skipped ({len(skipped)}): live service not available")
        print("\n".join(skipped))

    if regressions:
        print(f"\ncoverage regressions (tolerance {args.tolerance} pp):", file=sys.stderr)
        print("\n".join(regressions), file=sys.stderr)
        print(
            "\nIf the drop is intentional, refresh the baseline:\n"
            "  python3 scripts/ci/coverage_gate.py <report> --write-baseline",
            file=sys.stderr,
        )
        return 1

    print("\nno reported package regressed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
