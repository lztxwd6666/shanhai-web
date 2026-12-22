"""Compare a checked-in migration list with explicit steps on disposable SQLite."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

from verify import FIRST, ROOT, seed

SECOND = b"ALTER TABLE notes ADD COLUMN body TEXT NOT NULL DEFAULT 'ready';\n"


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-migration-plan-") as temporary:
        root = Path(temporary)
        migrations = root / "migrations"
        migrations.mkdir()
        project = root / "project"
        project.mkdir()
        source = project / "source.sqlite3"
        destination = project / "reviewed.sqlite3"
        seed(source)
        initial = source.read_bytes()
        first = migrations / "002 notes.sql"
        second = migrations / "005 body.sql"
        first.write_bytes(FIRST)
        second.write_bytes(SECOND)
        manifest = migrations / "plan.json"
        manifest.write_text(json.dumps({
            "schema_version": 1,
            "steps": [["2", "Create notes", first.name], ["5", "Add body", second.name]],
        }), encoding="utf-8")
        flags = ["--step", "2", "Create notes", str(first),
                 "--step", "5", "Add body", str(second)]
        plan = ["--plan", "../migrations/plan.json"]

        def run(steps, *extra):
            return subprocess.check_output(
                [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"),
                 "migrate", "--sqlite", source.name, *steps, *extra],
                cwd=project, timeout=85,
            )

        explicit = run(flags)
        assert run(plan) == explicit
        pending = [{"version": "5", "name": "Add body"}]
        assert json.loads(explicit)["pending"] == pending
        review = run(flags, "--review-copy", destination.name)
        assert run(plan, "--review-copy", destination.name) == review
        assert not destination.exists()
        result = json.loads(run(plan, "--apply-copy", destination.name,
                                "--approve-review", json.loads(review)["review_sha256"]))
        assert result["applied"] == pending
        assert source.read_bytes() == initial
        assert first.read_bytes() == FIRST and second.read_bytes() == SECOND
        with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT id, body FROM notes").fetchall() == [(1, "ready")]
            assert db.execute(
                "SELECT version, checksum FROM schema_migrations ORDER BY version"
            ).fetchall() == [(2, hashlib.sha256(FIRST).hexdigest()),
                             (5, hashlib.sha256(SECOND).hexdigest())]
        assert json.loads(run(plan))["pending"] == pending
        print("Manifest plan matches explicit preview and review; reviewed copy applied and independently read back")


if __name__ == "__main__":
    main()
