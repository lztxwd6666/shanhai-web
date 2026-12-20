"""Explicit review and exclusive publication for a disposable SQLite copy."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

from new import ROOT
from sqlite_snapshot import SIDECARS, copy_snapshot, require_no_sidecars, sidecar_paths, stamp

PACKAGE = "examples/sqlite_migrations"


class CopyError(ValueError):
    """A SQLite migration copy cannot be reviewed, applied, or published."""


def named_path(path: Path) -> Path:
    if not path.name or path.name == "..":
        raise CopyError("specify a database file, not a directory")
    return path.parent.resolve(strict=True) / path.name


def check_destination(source: Path, destination: Path) -> None:
    if destination == source or destination in sidecar_paths(source):
        raise CopyError("copy destination cannot alias the source database or a source sidecar")
    if destination.name.casefold().endswith(SIDECARS):
        raise CopyError("copy destination cannot use a SQLite sidecar suffix")
    if destination.exists() or destination.is_symlink():
        raise CopyError(f"refusing to overwrite {destination}")
    require_no_sidecars(destination)


def review_digest(
    source: Path, destination: Path, snapshot: Path, steps: list[dict[str, str]],
    reversal: dict[str, str] | None = None,
) -> str:
    snapshot_hash = hashlib.sha256()
    with snapshot.open("rb") as captured:
        for block in iter(lambda: captured.read(1024 * 1024), b""):
            snapshot_hash.update(block)
    binding = {
        "contract": "shanhai.sqlite-migration-copy.v1",
        "source": str(source),
        "destination": str(destination),
        "snapshot_sha256": snapshot_hash.hexdigest(),
        "steps": sorted(steps, key=lambda step: int(step["version"])),
    }
    if reversal is not None:
        binding["contract"] = "shanhai.sqlite-rename-rehearsal.v1"
        binding["reversal"] = reversal
    encoded = json.dumps(binding, sort_keys=True, separators=(",", ":")).encode("ascii")
    return hashlib.sha256(encoded).hexdigest()


def check_source(source: Path, original: tuple[int, ...]) -> None:
    if original != stamp(source.lstat()):
        raise CopyError("source database changed while preparing the migration copy")
    require_no_sidecars(source)


def moon_environment() -> dict[str, str]:
    """Keep relative toolchain paths anchored at the caller, not the build cwd."""
    env = os.environ.copy()
    if "PATH" in env:
        env["PATH"] = os.pathsep.join(
            os.path.abspath(entry or ".") for entry in env["PATH"].split(os.pathsep)
        )
    if env.get("MOON_HOME"):
        env["MOON_HOME"] = os.path.abspath(env["MOON_HOME"])
    return env


def run_native(
    argv: list[str], cwd: Path, timeout: int, operation: str, *,
    env: dict[str, str] | None = None,
) -> bytes:
    try:
        result = subprocess.run(argv, cwd=cwd, capture_output=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired as error:
        raise CopyError(f"{operation} did not finish within {timeout} seconds") from error
    if result.returncode:
        diagnostic = result.stderr.decode("utf-8", errors="replace").strip()
        raise CopyError(diagnostic or f"{operation} exited {result.returncode}")
    return result.stdout


def executable(build_output: bytes, target: Path) -> Path:
    try:
        records = [json.loads(line) for line in build_output.splitlines()]
        paths = [
            Path(record["path"]).resolve(strict=True)
            for record in records if isinstance(record, dict)
            and record.get("$message_type") == "artifact"
            and record.get("package") == "shanhai/shanhai/" + PACKAGE
            and record.get("target_backend") == "native"
        ]
    except (KeyError, TypeError, ValueError) as error:
        raise CopyError("could not decode Moon's native migration artifact") from error
    if len(paths) != 1 or not paths[0].is_relative_to(target.resolve()) or not paths[0].is_file():
        raise CopyError("Moon did not report exactly one private native migration executable")
    return paths[0]


def decode_report(report: bytes, steps_field: str) -> dict:
    try:
        outcome = json.loads(report)
    except ValueError as error:
        raise CopyError("native SQLite migration output was not JSON") from error
    if not isinstance(outcome, dict) or not isinstance(outcome.get(steps_field), list):
        raise CopyError(f"native SQLite migration output did not contain {steps_field} steps")
    return outcome


def run_working_copy(root: Path, operation: str, result_field: str) -> dict:
    target = root / "target"
    built = run_native(
        ["moon", "build", PACKAGE, "--target", "native", "--frozen", "--deny-warn",
         "--output-json", "--target-dir", str(target)],
        ROOT, 45, "SQLite migration build", env=moon_environment(),
    )
    report = run_native(
        [str(executable(built, target)), operation], root, 30, "SQLite migration copy",
    )
    return decode_report(report, result_field)


def apply_working_copy(root: Path) -> dict:
    return run_working_copy(root, "apply-working-copy", "applied")


def publish_copy(snapshot: Path, source: Path, destination: Path) -> None:
    check_destination(source, destination)
    with tempfile.TemporaryDirectory(prefix=".shanhai-migration-", dir=destination.parent) as directory:
        complete = Path(directory) / "complete.sqlite3"
        copy_snapshot(snapshot, complete)
        complete.chmod(0o600)
        check_destination(source, destination)
        try:
            os.link(complete, destination, follow_symlinks=False)
        except FileExistsError as error:
            raise CopyError(f"refusing to overwrite {destination}") from error
