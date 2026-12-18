"""Combine input plans for explicitly listed local modules without building."""
import argparse
import json
import re
from pathlib import Path

from dev_inputs import (
    REBUILD_NEEDED,
    ScanError,
    add_test_profile_argument,
    load_baseline,
    rebuild_plan,
    snapshot,
)

MAX_MODULES = 4
LABEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,31}")


def add_arguments(parser: argparse.ArgumentParser) -> None:
    add_test_profile_argument(parser)
    parser.add_argument(
        "--exit-code-on-change", action="store_true",
        help="exit 3 when any listed module has tracked changes",
    )
    parser.add_argument(
        "--module", action="append", nargs=3, required=True,
        metavar=("LABEL", "PROJECT", "SNAPSHOT"),
        help=f"compare one labelled module with its saved snapshot (up to {MAX_MODULES})",
    )


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    if len(args.module) > MAX_MODULES:
        parser.error(f"workspace-plan accepts at most {MAX_MODULES} modules")
    labels = set()
    for label, _, _ in args.module:
        if not LABEL.fullmatch(label):
            parser.error(
                "module labels need 1 to 32 ASCII letters, digits, dots, hyphens or "
                "underscores, starting with a letter or digit"
            )
        if label in labels:
            parser.error(f"duplicate module label: {label}")
        labels.add(label)

    modules = {}
    for label, project, baseline in sorted(args.module):
        try:
            saved = load_baseline(Path(baseline), include_tests=args.include_tests)
            current = snapshot(Path(project), include_tests=args.include_tests)
            modules[label] = rebuild_plan(saved, current)
        except ScanError as error:
            parser.exit(1, f"workspace plan {label}: {error}\n")
    result = {
        "rebuild": any(plan["rebuild"] for plan in modules.values()),
        "modules": modules,
    }
    print(json.dumps(result, indent=2))
    if args.exit_code_on_change and result["rebuild"]:
        return REBUILD_NEEDED
    return 0
