"""Preview pending SQLite migrations, or explicitly apply to a new copy.

Only explicit SQLite snapshots are accepted; PostgreSQL and MySQL are not CLI
backends, and MySQL has no migration execution runner in 1.x.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import migration_copy
import migration_schema
from moon_env import moon_environment
from new import ROOT
from sqlite_snapshot import SnapshotError, copy_snapshot, open_regular, stamp

PREVIEW = "examples/sqlite_migrations"
MAX_STEPS = 64
MAX_NAME_BYTES = 128
MAX_SQL_BYTES = 256 * 1024
MAX_PLAN_SQL_BYTES = 1024 * 1024
MAX_MANIFEST_BYTES = 64 * 1024


class PreviewError(ValueError):
    """The supplied migration plan cannot be reviewed."""


def step_version(text: str) -> int:
    try:
        version = int(text) if len(text) <= 20 else None
    except ValueError:
        version = None
    if version is None or str(version) != text or not -(2**63) <= version < 2**63:
        raise PreviewError("migration version must be a canonical signed 64-bit decimal integer")
    return version


def read_sql(path: Path, limit: int) -> bytes:
    with open_regular(path) as (sql, before):
        if before.st_size > limit:
            raise PreviewError("SQL exceeds the 256 KiB per-step or 1 MiB total limit")
        content = sql.read(limit + 1)
        if len(content) > limit:
            raise PreviewError("SQL exceeds the 256 KiB per-step or 1 MiB total limit")
        if len(content) != before.st_size or stamp(before) != stamp(os.fstat(sql.fileno())):
            raise PreviewError("a migration SQL input changed while reading")
    return content


def read_plan(arguments: list[list[str]]) -> list[dict[str, str]]:
    if not 1 <= len(arguments) <= MAX_STEPS:
        raise PreviewError("provide between 1 and 64 migration steps")
    steps = []
    seen = set()
    left = MAX_PLAN_SQL_BYTES
    for version_text, name, path in arguments:
        version = step_version(version_text)
        if version in seen:
            raise PreviewError(f"duplicate migration version {version}")
        seen.add(version)
        try:
            if not 1 <= len(name.encode("utf-8")) <= MAX_NAME_BYTES:
                raise PreviewError("migration names must be 1 to 128 UTF-8 bytes")
            content = read_sql(Path(path), min(MAX_SQL_BYTES, left))
            sql = content.decode("utf-8")
        except UnicodeError as error:
            raise PreviewError(f"migration {version}: name and SQL must be valid UTF-8") from error
        if "\x00" in sql:
            raise PreviewError(f"migration {version}: SQL must not contain NUL")
        left -= len(content)
        steps.append({"version": version_text, "name": name, "sql": sql})
    return steps


def manifest_object(pairs: list[tuple[str, object]]) -> dict:
    result = dict(pairs)
    if len(result) != len(pairs):
        raise PreviewError("migration plan contains duplicate object keys")
    return result


def read_manifest(path: Path) -> list[list[str]]:
    """Capture a versioned list of sibling SQL filenames, not executable code."""
    with open_regular(path) as (stream, before):
        if before.st_size > MAX_MANIFEST_BYTES:
            raise PreviewError("migration plan exceeds 64 KiB")
        content = stream.read(MAX_MANIFEST_BYTES + 1)
        if len(content) > MAX_MANIFEST_BYTES:
            raise PreviewError("migration plan exceeds 64 KiB")
        if len(content) != before.st_size or stamp(before) != stamp(os.fstat(stream.fileno())):
            raise PreviewError("migration plan changed while reading")
    try:
        document = json.loads(content.decode("utf-8"), object_pairs_hook=manifest_object)
    except PreviewError:
        raise
    except (UnicodeError, ValueError, RecursionError) as error:
        raise PreviewError("migration plan must be valid UTF-8 JSON") from error
    if (not isinstance(document, dict) or set(document) != {"schema_version", "steps"}
            or type(document["schema_version"]) is not int or document["schema_version"] != 1
            or not isinstance(document["steps"], list)):
        raise PreviewError("migration plan requires schema_version 1 and a steps array")
    if not 1 <= len(document["steps"]) <= MAX_STEPS:
        raise PreviewError("provide between 1 and 64 migration steps")
    arguments = []
    for step in document["steps"]:
        if (not isinstance(step, list) or len(step) != 3
                or not all(isinstance(value, str) for value in step)):
            raise PreviewError("migration plan steps must be [VERSION, NAME, SQL_FILE] strings")
        version, name, filename = step
        if (not filename or filename in (".", "..") or "/" in filename
                or "\\" in filename or "\x00" in filename):
            raise PreviewError("migration plan SQL_FILE must be a sibling filename")
        try:
            filename.encode("utf-8")
        except UnicodeError as error:
            raise PreviewError("migration plan SQL_FILE must be valid UTF-8") from error
        arguments.append([version, name, str(path.parent / filename)])
    return arguments


def native_preview(
    snapshot: Path, plan: Path, target: Path, *, allow_empty_schema: bool = False,
) -> bytes:
    inputs = [str(snapshot), str(plan)]
    if allow_empty_schema:
        inputs.append("allow-empty-schema")
    try:
        result = subprocess.run(
            ["moon", "run", PREVIEW, "--target", "native", "--frozen", "--deny-warn",
             "--target-dir", str(target), "--", *inputs],
            cwd=ROOT, capture_output=True, timeout=45, env=moon_environment(),
        )
    except subprocess.TimeoutExpired as error:
        raise PreviewError("SQLite migration preview did not finish within 45 seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise PreviewError(diagnostic or f"native migration preview exited {result.returncode}")
    if not result.stdout:
        raise PreviewError("native migration preview emitted no report")
    return result.stdout


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--sqlite", required=True, type=Path, help="existing local SQLite snapshot")
    plan_input = parser.add_mutually_exclusive_group(required=True)
    plan_input.add_argument(
        "--step", action="append", nargs=3,
        metavar=("VERSION", "NAME", "SQL_FILE"), help="explicit migration step; repeat for the full plan",
    )

    plan_input.add_argument(
        "--plan", type=Path, metavar="FILE", help="versioned JSON list of migration steps",
    )
    copy_mode = parser.add_mutually_exclusive_group()
    copy_mode.add_argument(
        "--review-copy", type=Path, metavar="NEW_FILE", help="review an explicit new disposable destination",
    )
    copy_mode.add_argument(
        "--apply-copy", type=Path, metavar="NEW_FILE", help="apply trusted SQL to a reviewed new disposable copy",
    )
    copy_mode.add_argument(
        "--exit-code-on-pending", action="store_true",
        help="return 3 when read-only preview reports pending steps",
    )
    reverse_mode = parser.add_mutually_exclusive_group()
    reverse_mode.add_argument(
        "--reverse-rename", nargs=4, metavar=("VERSION", "TABLE", "FROM", "TO"),
        help="rehearse one column rename on a new copy, reversing the latest verified step",
    )
    reverse_mode.add_argument(
        "--reverse-index", nargs=4, metavar=("VERSION", "TABLE", "INDEX", "COLUMN"),
        help="rehearse removing one ordinary index created by the latest verified step on a new copy",
    )
    parser.add_argument(
        "--expect-schema", type=Path, metavar="SQLITE_FILE",
        help="require an exact desired schema before publishing a forward copy",
    )
    parser.add_argument("--approve-review", metavar="SHA256", help="required checksum from --review-copy")


def verify_flags(parser: argparse.ArgumentParser, args: argparse.Namespace) -> None:
    if args.reverse_rename is not None and args.review_copy is None and args.apply_copy is None:
        parser.error("--reverse-rename requires --review-copy or --apply-copy")
    if args.reverse_index is not None and args.review_copy is None and args.apply_copy is None:
        parser.error("--reverse-index requires --review-copy or --apply-copy")
    if args.expect_schema is not None and (
        (args.review_copy is None and args.apply_copy is None)
        or args.reverse_rename is not None or args.reverse_index is not None
    ):
        parser.error("--expect-schema requires forward --review-copy or --apply-copy")
    digest = args.approve_review
    if args.apply_copy is None:
        if digest is not None:
            parser.error("--approve-review requires --apply-copy")
    elif digest is None or len(digest) != 64 or any(ch not in "0123456789abcdef" for ch in digest):
        parser.error("--apply-copy requires --approve-review with a lowercase SHA-256 digest")


def read_reversal(values: list[str]) -> dict[str, str]:
    version, table, source, target = values
    step_version(version)
    if any(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,62}", name) is None
           for name in (table, source, target)):
        raise PreviewError("rename requires simple ASCII table and column names")
    if source.lower() == target.lower():
        raise PreviewError("rename source and destination must be distinct")
    return {
        "version": version, "table": table, "from": source, "to": target,
        "statement": f'ALTER TABLE main."{table}" RENAME COLUMN "{source}" TO "{target}"',
    }


def check_forward_rename(steps: list[dict[str, str]], reversal: dict[str, str]) -> None:
    """Require the named forward file to contain precisely the inverse operation."""
    def identifier(name: str) -> str:
        token = re.escape(name)
        return rf'(?:{token}|"{token}")'

    table = identifier(reversal["table"])
    old, new = identifier(reversal["to"]), identifier(reversal["from"])
    main = identifier("main")
    statement = (
        rf"\s*ALTER\s+TABLE\s+(?:{main}\s*\.\s*)?{table}"
        rf"\s+RENAME\s+COLUMN\s+{old}\s+TO\s+{new}\s*;?\s*"
    )
    sql = next((step["sql"] for step in steps if step["version"] == reversal["version"]), "")
    if re.fullmatch(statement, sql, flags=re.ASCII | re.IGNORECASE) is None:
        raise PreviewError("rename reversal requires a single matching forward ALTER TABLE statement")


def read_index_reversal(values: list[str]) -> dict[str, str]:
    version, table, index, column = values
    step_version(version)
    if any(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,62}", name) is None
           for name in (table, index, column)):
        raise PreviewError("index reversal requires simple ASCII identifiers")
    if table.lower() == "schema_migrations" or any(
        name.lower().startswith("sqlite_") for name in (table, index)
    ):
        raise PreviewError("index reversal requires an ordinary application index")
    return {
        "kind": "index", "version": version, "table": table,
        "index": index, "column": column, "statement": f'DROP INDEX main."{index}"',
    }


def check_index_sql(sql: str, reversal: dict[str, str]) -> None:
    """Accept exactly the creation of the selected ordinary single-column index."""
    def identifier(name: str) -> str:
        token = re.escape(name)
        return rf'(?:{token}|"{token}")'

    table, index, column = (identifier(reversal[key]) for key in ("table", "index", "column"))
    main = identifier("main")
    statement = (
        rf"\s*CREATE\s+INDEX\s+(?:{main}\s*\.\s*)?{index}"
        rf"\s+ON\s+{table}\s*\(\s*{column}\s*\)\s*;?\s*"
    )
    if re.fullmatch(statement, sql, flags=re.ASCII | re.IGNORECASE) is None:
        raise PreviewError("index reversal requires a single matching ordinary CREATE INDEX statement")


def index_reversal_report(
    args: argparse.Namespace, root: Path, source: Path, destination: Path,
    snapshot: Path, original: tuple[int, ...], digest: str, reversal: dict[str, str],
    steps: list[dict[str, str]],
) -> dict:
    apply = args.apply_copy is not None
    if apply and digest != args.approve_review:
        raise migration_copy.CopyError("index review no longer matches; run --review-copy again")
    forward = next((step["sql"] for step in steps if step["version"] == reversal["version"]), "")
    check_index_sql(forward, reversal)
    (root / "reversal.json").write_text(json.dumps(reversal), encoding="utf-8")
    operation = "reverse-working-index" if apply else "review-working-index"
    result = migration_copy.run_working_copy(root, operation, "reversed" if apply else "reversal")
    # The native private-copy operation checks index structure and returns the
    # captured catalog declaration. Never publish a catalog shape that differs
    # from the single supported creation, even if the old ledger still matches.
    catalog_sql = result.get("catalog_sql")
    if not isinstance(catalog_sql, str):
        raise migration_copy.CopyError("index review did not report its catalog declaration")
    check_index_sql(catalog_sql, reversal)
    migration_copy.check_source(source, original)
    if apply:
        migration_copy.publish_copy(snapshot, source, destination)
    return {**result, "source": str(source), "destination": str(destination), "review_sha256": digest}


def reversal_report(
    args: argparse.Namespace, root: Path, source: Path, destination: Path,
    snapshot: Path, original: tuple[int, ...], digest: str, reversal: dict[str, str],
    steps: list[dict[str, str]],
) -> dict:
    (root / "reversal.json").write_text(json.dumps(reversal), encoding="utf-8")
    apply = args.apply_copy is not None
    if apply and digest != args.approve_review:
        raise migration_copy.CopyError("rename review no longer matches; run --review-copy again")
    if apply:
        check_forward_rename(steps, reversal)
    operation = "reverse-working-copy" if apply else "review-working-rename"
    result = migration_copy.run_working_copy(root, operation, "reversed" if apply else "reversal")
    if not apply:
        check_forward_rename(steps, reversal)
    migration_copy.check_source(source, original)
    if apply:
        migration_copy.publish_copy(snapshot, source, destination)
    return {**result, "source": str(source), "destination": str(destination), "review_sha256": digest}


def pending_checksums(
    pending: list[dict[str, str]], steps: list[dict[str, str]],
) -> list[dict[str, str]]:
    captured = {step["version"]: step for step in steps}
    checksums = []
    for item in pending:
        version = item.get("version") if isinstance(item, dict) else None
        step = captured.get(version) if isinstance(version, str) else None
        if step is None or item.get("name") != step["name"]:
            raise migration_copy.CopyError("pending migration did not match the captured plan")
        checksums.append({
            "version": step["version"],
            "sha256": hashlib.sha256(step["sql"].encode("utf-8")).hexdigest(),
        })
    return checksums


def copy_report(
    args: argparse.Namespace, steps: list[dict[str, str]], root: Path,
    snapshot: Path, plan: Path,
) -> bytes:
    source = migration_copy.named_path(args.sqlite)
    chosen = args.apply_copy if args.apply_copy is not None else args.review_copy
    destination = migration_copy.named_path(chosen)
    migration_copy.check_destination(source, destination)
    original = stamp(source.lstat())
    copy_snapshot(source, snapshot)
    reversal = read_reversal(args.reverse_rename) if args.reverse_rename is not None else None
    if args.reverse_index is not None:
        reversal = read_index_reversal(args.reverse_index)
    expected = expected_stamp = expected_capture = expected_catalog = None
    if args.expect_schema is not None:
        expected = migration_copy.named_path(args.expect_schema)
        migration_copy.check_destination(expected, destination)
        expected_stamp = stamp(expected.lstat())
        expected_capture = root / "expected.sqlite3"
        copy_snapshot(expected, expected_capture)
        expected_catalog = migration_schema.read_catalog(expected_capture)
    digest = migration_copy.review_digest(
        source, destination, snapshot, steps, reversal,
        expected_schema=(expected, expected_capture) if expected is not None else None,
    )
    if args.reverse_index is not None:
        result = index_reversal_report(
            args, root, source, destination, snapshot, original, digest, reversal, steps,
        )
    elif reversal is not None:
        result = reversal_report(
            args, root, source, destination, snapshot, original, digest, reversal, steps,
        )
    elif args.apply_copy is None:
        report_bytes = native_preview(snapshot, plan, root / "target", allow_empty_schema=True)
        result = migration_copy.decode_report(report_bytes, "pending")
        result["pending_checksums"] = pending_checksums(result["pending"], steps)
        migration_copy.check_source(source, original)
        result.update(source=str(source), destination=str(destination), review_sha256=digest)
    else:
        if digest != args.approve_review:
            raise migration_copy.CopyError("review no longer matches; run --review-copy again")
        result = migration_copy.apply_working_copy(root)
        if expected is not None:
            if migration_schema.read_catalog(snapshot) != expected_catalog:
                raise migration_copy.CopyError("rehearsed schema does not match the expected snapshot")
            migration_copy.check_source(expected, expected_stamp)
            result["schema_matches"] = True
        migration_copy.check_source(source, original)
        migration_copy.publish_copy(snapshot, source, destination)
        result.update(destination=str(destination), review_sha256=digest)
    if expected is not None:
        if args.apply_copy is None:
            migration_copy.check_source(expected, expected_stamp)
        result["expected_schema"] = str(expected)
    return (json.dumps(result, ensure_ascii=True, separators=(",", ":")) + "\n").encode("ascii")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    verify_flags(parser, args)
    status = 0
    try:
        steps = read_plan(read_manifest(args.plan) if args.plan is not None else args.step)
        with tempfile.TemporaryDirectory(prefix="shanhai-migrate-") as temporary:
            root = Path(temporary)
            snapshot = root / "database.sqlite3"
            plan = root / "plan.json"
            plan.write_text(json.dumps(steps, ensure_ascii=False), encoding="utf-8")
            if args.review_copy is None and args.apply_copy is None:
                source = migration_copy.named_path(args.sqlite)
                original = stamp(source.lstat())
                copy_snapshot(source, snapshot)
                report_bytes = native_preview(
                    snapshot, plan, root / "target", allow_empty_schema=True,
                )
                migration_copy.check_source(source, original)
                if args.exit_code_on_pending:
                    pending = migration_copy.decode_report(report_bytes, "pending")["pending"]
                    status = 3 if pending else 0
            else:
                report_bytes = copy_report(args, steps, root, snapshot, plan)
        sys.stdout.buffer.write(report_bytes)
    except (OSError, PreviewError, SnapshotError, migration_copy.CopyError) as error:
        parser.exit(1, f"migrate: {error}\n")
    return status
