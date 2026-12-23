#!/usr/bin/env python3
"""Compile and format live PostgreSQL/MySQL schema-codegen output.

The probe connects to the database endpoints configured by ``SHANHAI_PG_*``
and ``SHANHAI_MYSQL_*`` (same CI defaults as the database job), creates one
supported table per backend, renders MoonBit source through the package's live
introspection, writes both outputs into a temporary package inside the
checkout, and verifies that ``moon check --target native --deny-warn`` accepts
them. It then runs ``moon fmt`` and requires a byte-stable result: a second
``moon fmt`` pass and ``moon fmt --check`` leave the formatted package
unchanged, and the formatted source still passes ``moon check --target native
--deny-warn``. Tables and the temporary package are removed on every exit
path. The script never skips: any connection, render, check, or formatting
failure exits nonzero.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROBE = "examples/db_codegen_probe"
TARGETS = (
    ("postgres", "shanhai_codegen_pg_loop", "PgCodegenLoopRow", "pg_model.mbt"),
    ("mysql", "shanhai_codegen_mysql_loop", "MysqlCodegenLoopRow", "mysql_model.mbt"),
)
PACKAGE_CONFIG = (
    'supported_targets = "-all+native"\n\n'
    "import {\n"
    '  "lztxwd6666/shanhai-web/db",\n'
    "}\n"
)


class LoopError(RuntimeError):
    """One step of the live codegen loop failed."""


def run(args: list[str], *, timeout: int) -> str:
    try:
        result = subprocess.run(
            args, cwd=ROOT, capture_output=True, text=True, timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise LoopError(f"{' '.join(args)} did not finish within {timeout}s") from error
    if result.returncode:
        detail = (result.stderr or result.stdout).strip()
        raise LoopError(
            f"{' '.join(args)} exited {result.returncode}: {detail}"
        )
    return result.stdout


def main() -> int:
    work = Path(tempfile.mkdtemp(prefix="shanhai-codegen-loop-", dir=ROOT))
    created: list[tuple[str, str]] = []
    failure: str | None = None
    try:
        (work / "moon.pkg").write_text(PACKAGE_CONFIG, encoding="utf-8")
        for backend, table, row_type, filename in TARGETS:
            created.append((backend, table))
            stdout = run(
                [
                    "moon", "run", PROBE, "--target", "native", "--frozen",
                    "--deny-warn", "--", backend, "render", table, row_type,
                ],
                timeout=180,
            )
            source = (stdout.rstrip("\n") + "\n").encode("utf-8")
            if not source.startswith(b"pub(all) struct "):
                raise LoopError(f"{backend} generator emitted unexpected source")
            (work / filename).write_bytes(source)
            print(
                f"{backend}: rendered {len(source)} bytes for {row_type} on {table}"
            )
        package = str(work.relative_to(ROOT))
        check_command = [
            "moon", "check", package, "--target", "native", "--deny-warn",
        ]
        run(check_command, timeout=180)
        print(f"{' '.join(check_command)} passed")
        run(["moon", "fmt", package], timeout=120)
        formatted = {path.name: path.read_bytes() for path in work.glob("*.mbt")}
        run(["moon", "fmt", "--check", package], timeout=120)
        run(["moon", "fmt", package], timeout=120)
        again = {path.name: path.read_bytes() for path in work.glob("*.mbt")}
        if formatted != again:
            changed = sorted(
                name for name in formatted if formatted[name] != again.get(name)
            )
            raise LoopError(
                f"moon fmt is not byte-stable across a second pass: {', '.join(changed)}"
            )
        run(check_command, timeout=180)
        print(
            "moon fmt reached a byte-stable idempotent result "
            "(second pass and --check left no diff; formatted source re-checks)"
        )
        print("moon version:", run(["moon", "version"], timeout=30).strip())
    except (LoopError, OSError) as error:
        failure = str(error)
    finally:
        cleanup_failures = []
        for backend, table in created:
            try:
                run(
                    [
                        "moon", "run", PROBE, "--target", "native", "--frozen",
                        "--deny-warn", "--", backend, "cleanup", table, "Unused",
                    ],
                    timeout=180,
                )
            except (LoopError, OSError) as error:
                cleanup_failures.append(f"{backend} cleanup failed: {error}")
        shutil.rmtree(work, ignore_errors=True)
        if work.exists():
            cleanup_failures.append(f"temporary package still exists: {work}")
    if cleanup_failures:
        for message in cleanup_failures:
            print(f"db_codegen_loopback: {message}", file=sys.stderr)
        return 1
    if failure is not None:
        print(f"db_codegen_loopback: {failure}", file=sys.stderr)
        return 1
    print("live PostgreSQL/MySQL codegen compiled and formatted cleanly; tables and temporary files removed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
