"""Unit tests for the local release dry-run checks."""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("release_check.py")
VERSION = "1.1.0"


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def make_repo(root: Path, *, moon_version: str = VERSION, script_version: str = VERSION) -> None:
    write(root / "moon.mod", f'name = "shanhai/shanhai"\nversion = "{moon_version}"\n')
    write(
        root / "scripts" / "shanhai.py",
        "import json\n"
        f"print(json.dumps({{'module': 'shanhai/shanhai', 'version': {script_version!r}}}))\n",
    )
    write(root / "README.md", "# Shanhai\n")
    write(root / "LICENSE", "Apache-2.0\n")
    write(
        root / "CHANGELOG.md",
        "# Changelog\n\n## Unreleased\n\n### Added — something\n\nA real entry.\n",
    )
    write(
        root / "docs" / "RELEASING.md",
        "# Releasing Shanhai\n\n## Cadence\n\nText.\n\n## Release checklist\n\n1. Do it.\n\n"
        "## Distribution under the no-mooncakes decision\n\nText.\n",
    )
    write(root / "docs" / "COMPATIBILITY.md", "# Compatibility\n")
    write(root / "docs" / "PRODUCTION-READINESS.md", "# Production readiness\n")
    write(root / "server" / "tls" / "test_fixtures" / "cert.pem", "synthetic fixture\n")
    write(root / "server" / "tls" / "test_fixtures" / "key.pem", "synthetic fixture\n")


def snapshot_tree(root: Path) -> dict[str, str]:
    return {
        path.relative_to(root).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(root.rglob("*")) if path.is_file()
    }


class ReleaseCheckTest(unittest.TestCase):
    def run_check(self, root: Path):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--root", str(root)],
            text=True, capture_output=True, check=False,
        )

    def test_clean_repository_passes_and_does_not_modify_files(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_repo(root)
            before = snapshot_tree(root)
            result = self.run_check(root)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("release check: PASS", result.stdout)
            self.assertIn("[PASS] module version matches shanhai.py version: 1.1.0", result.stdout)
            self.assertIn("source archive dry-run", result.stdout)
            self.assertIn("temporary directory removed", result.stdout)
            self.assertEqual(snapshot_tree(root), before)

    def test_version_mismatch_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_repo(root, moon_version="1.2.0", script_version=VERSION)
            result = self.run_check(root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("moon.mod version '1.2.0' != shanhai.py version '1.1.0'", result.stderr)
            self.assertIn("[FAIL] module version matches", result.stdout)

    def test_missing_or_empty_changelog_section_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_repo(root)
            write(root / "CHANGELOG.md", "# Changelog\n\n## 0.9.0\n\nOld.\n")
            result = self.run_check(root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("no Unreleased or 1.1.0 section", result.stderr)
            write(root / "CHANGELOG.md", "# Changelog\n\n## Unreleased\n\n### Nothing\n\n## 1.0.0\n\nOld.\n")
            result = self.run_check(root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("release section is empty", result.stderr)
            write(root / "CHANGELOG.md", "# Changelog\n\n## 1.1.0\n\nReleased entry.\n")
            result = self.run_check(root)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_required_file_or_releasing_section_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_repo(root)
            (root / "LICENSE").unlink()
            result = self.run_check(root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("missing required release file: LICENSE", result.stderr)
            write(root / "LICENSE", "Apache-2.0\n")
            write(root / "docs" / "RELEASING.md", "# Releasing Shanhai\n\n## Cadence\n")
            result = self.run_check(root)
            self.assertEqual(result.returncode, 1)
            self.assertIn("missing section: ## Release checklist", result.stderr)

    def test_forbidden_sensitive_and_temporary_artifacts_fail(self):
        for relative in (".env", "docs/secret.key", "coverage.txt", "notes.tmp", "run.log"):
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                make_repo(root)
                write(root / relative, "artifact\n")
                result = self.run_check(root)
                self.assertEqual(result.returncode, 1)
                self.assertIn(relative, result.stderr)
                self.assertIn("source archive dry-run skipped", result.stdout)

    def test_ignored_build_outputs_are_not_in_the_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_repo(root)
            write(root / "_build" / "secret.key", "ignored\n")
            write(root / "_build" / "coverage.txt", "ignored\n")
            result = self.run_check(root)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("release check: PASS", result.stdout)


if __name__ == "__main__":
    unittest.main()
