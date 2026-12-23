#!/usr/bin/env python3
"""Reproduce each positive H3 provider witness in an isolated committed checkout."""
from __future__ import annotations

import argparse
import ctypes
import hashlib
import importlib.metadata
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))
from coverage_absolute import read_points  # noqa: E402

SCENARIOS = {
    "root": ("root", "h3 GET / -> 200 b'hello over h3'"),
    "streamed-form": ("streamed form", "h3 streamed comparison POST: exact UTF-8 receipt without Content-Length"),
    "grouped-response": ("grouped response", "h3 grouped response: both complete writes and exact declared length"),
    "preferences": ("preferences", "h3 preference cookies: separate Set-Cookie and split Cookie fields verified on two sequential streams"),
}
RESULT = "Total tests: 1, passed: 1, failed: 0."
ENV_KEYS = ("PATH", "HOME", "MOON_HOME", "PYTHONPATH", "LD_LIBRARY_PATH", "TMPDIR",
            "LANG", "LC_ALL", "LC_CTYPE", "XDG_CACHE_HOME", "XDG_DATA_HOME")


def git(*args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def preflight(library: Path, env: dict[str, str]) -> dict:
    if Path(shutil.which("python3") or "").resolve() != Path(sys.executable).resolve():
        raise ValueError("run this command with the same python3 executable used by the peer")
    provider = ctypes.CDLL(str(library))
    provider.quiche_version.restype = ctypes.c_char_p
    version = provider.quiche_version().decode("ascii")
    aioquic = importlib.metadata.version("aioquic")
    if (version, aioquic) != ("0.30.1", "1.9.3"):
        raise ValueError(f"expected libquiche 0.30.1 / aioquic 1.9.3, got {version} / {aioquic}")
    with library.open("rb") as source:
        provider_sha256 = hashlib.file_digest(source, "sha256").hexdigest()
    return {
        "libquiche": version, "provider_sha256": provider_sha256,
        "aioquic": aioquic, "python": sys.version.split()[0],
        "moon": subprocess.check_output(["moon", "version"], env=env, text=True).strip(),
        "moonc": subprocess.check_output(["moonc", "-v"], env=env, text=True).strip(),
    }


def verify_log(log: str, marker: str) -> None:
    lines = [line.strip() for line in log.splitlines()]
    if lines.count(RESULT) != 1 or lines.count(marker) != 1:
        raise ValueError("missing unique 1/1 test result or exact independent peer receipt")


def summarize(report: str) -> dict:
    # Validate all rows, uniqueness, and exact report Total using the existing
    # checker, but do not apply broad-run package thresholds to one witness.
    read_points(report, {"quic": (1, 1)})
    rows = {}
    total = None
    for line in report.splitlines():
        match = re.fullmatch(r"([\w./-]+\.mbt): (\d+)/(\d+)", line.strip())
        if match and (match[1].startswith("quic/") or match[1].startswith("server/h3")):
            rows[match[1]] = [int(match[2]), int(match[3])]
        match = re.fullmatch(r"Total: (\d+)/(\d+)", line.strip())
        if match:
            total = [int(match[1]), int(match[2])]
    if not total or not total[0] or not rows.get("quic/lib.mbt", [0])[0] or not rows.get("quic/udp.mbt", [0])[0]:
        raise ValueError("missing nonzero provider-backed coverage rows")
    return {"total": total, "source_points": rows,
            "report_sha256": hashlib.sha256(report.encode("utf-8")).hexdigest()}


def run_case(archive: bytes, env: dict[str, str], output: Path, name: str, case: tuple[str, str]) -> dict:
    label, marker = case
    with tempfile.TemporaryDirectory(prefix=f"shanhai-h3-{name}-") as temporary:
        checkout = Path(temporary) / "source"
        checkout.mkdir()
        with tarfile.open(fileobj=io.BytesIO(archive), mode="r:") as contents:
            contents.extractall(checkout, filter="data")
        certs = Path(temporary) / "certs"
        certs.mkdir()
        case_env = dict(env, SHANHAI_H3_COVERAGE_CERT_DIR=str(certs))
        subprocess.run(
            [sys.executable, "-B", "-c", "import sys; from pathlib import Path; sys.path.insert(0,'scripts/load'); from h3_smoke import make_fixtures; make_fixtures(Path(sys.argv[1]))", str(certs)],
            cwd=checkout, env=case_env, check=True, timeout=30,
        )
        result = subprocess.run(
            ["moon", "test", "server/h3_provider_coverage_wbtest.mbt",
             "--filter", f"provider-backed authenticated HTTP3 {label} coverage",
             "--target", "native", "--enable-coverage", "--frozen", "--deny-warn"],
            env=case_env, cwd=checkout, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=300,
        )
        (output / f"{name}.log").write_text(result.stdout, encoding="utf-8")
        result.check_returncode()
        verify_log(result.stdout, marker)
        if not any(path.stat().st_size for path in checkout.glob("_build/**/*.trace.source")):
            raise ValueError("missing fresh nonempty coverage trace source")
        report = subprocess.check_output(
            ["moon", "coverage", "report", "-f", "full_summary"],
            cwd=checkout, env=case_env, text=True, timeout=60,
        )
        summary = summarize(report)
        (output / f"{name}.txt").write_text(report, encoding="utf-8")
        print(f"{name}: 1/1, independently verified, {summary['total'][0]}/{summary['total'][1]}", flush=True)
        return summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--revision", default="HEAD", help="committed source to archive")
    parser.add_argument("--quiche-lib", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path, help="new report directory")
    args = parser.parse_args()
    commit = git("rev-parse", "--verify", "--end-of-options", f"{args.revision}^{{commit}}").decode().strip()
    tree = git("rev-parse", f"{commit}^{{tree}}").decode().strip()
    library = args.quiche_lib.resolve(strict=True)
    env = {key: os.environ[key] for key in ENV_KEYS if key in os.environ}
    env["SHANHAI_QUICHE_LIB"] = str(library)
    versions = preflight(library, env)
    archive = git("archive", "--format=tar", commit)
    output = args.output.resolve()
    output.mkdir()
    results = {name: run_case(archive, env, output, name, case) for name, case in SCENARIOS.items()}
    manifest = {"commit": commit, "tree": tree, "versions": versions,
                "scenarios": results, "scope": "separate positive MoonBit coverage reports; not a merged or native provider report"}
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
