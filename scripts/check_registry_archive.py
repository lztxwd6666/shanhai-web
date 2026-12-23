#!/usr/bin/env python3
"""Verify the real Moon package artifact without uploading it."""
from pathlib import Path, PurePosixPath
import re
import subprocess
import tempfile
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
MODULE = "lztxwd6666/shanhai-web"
REQUIRED = {
    "moon.mod", "README.md", "LICENSE", "CHANGELOG.md",
    "docs/assets/readme-hero.svg", "docs/assets/readme-request-flow.svg",
    "web/moon.pkg", "server/moon.pkg", "server/tls/openssl_adapter.c",
    "db/sqlite_adapter.c", "quic/quiche_adapter.c",
}


def main():
    module = (ROOT / "moon.mod").read_text(encoding="utf-8")
    name = re.search(r'^name\s*=\s*"([^"]+)"$', module, re.M).group(1)
    version = re.search(r'^version\s*=\s*"([^"]+)"$', module, re.M).group(1)
    if name != MODULE:
        raise RuntimeError(f"unexpected registry module: {name}")
    filename = f"{MODULE.replace('/', '-')}-{version}.zip"
    with tempfile.TemporaryDirectory(prefix="shanhai-registry-archive-") as scratch:
        target = Path(scratch) / "build"
        subprocess.run(
            ["moon", "package", "--frozen", "--target-dir", str(target)],
            cwd=ROOT, check=True, timeout=120,
        )
        with ZipFile(target / "publish" / filename) as archive:
            names = archive.namelist()
            missing = REQUIRED - set(names)
            if missing:
                raise RuntimeError(f"package is missing: {sorted(missing)}")
            if len(names) != len(set(names)):
                raise RuntimeError("duplicate package members")
            unexpected = [
                name for name in names
                if name.startswith(("_build/", ".mooncakes/", "examples/", "skills/", ".github/",
                                    "server/tls/test_fixtures/"))
                or (name.startswith("docs/") and name not in REQUIRED)
                or PurePosixPath(name).suffix.lower() in {".pem", ".key"}
            ]
            if unexpected:
                raise RuntimeError(f"unexpected registry entries: {sorted(unexpected)}")
            for name in sorted(REQUIRED):
                if archive.read(name) != (ROOT / name).read_bytes():
                    raise RuntimeError(f"packaged bytes differ: {name}")
    print(f"verified {filename}: {len(names)} entries; module, README assets and native adapters present")


if __name__ == "__main__":
    main()
