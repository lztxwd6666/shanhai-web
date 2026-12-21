"""Drive copy-only migration application using only disposable SQLite fixtures."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile

from verify import FIRST, ROOT, seed

NEXT = b"""ALTER TABLE notes ADD COLUMN body TEXT NOT NULL DEFAULT 'reviewed';
UPDATE notes SET body = 'copied' WHERE id = 1;
"""
CONFLICT = b"CREATE TABLE notes(id INTEGER PRIMARY KEY);\n"


def migrate(source, steps, *flags, expected_status=0, diagnostic=None):
    result = subprocess.run(
        [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"), "migrate", "--sqlite", str(source),
         *steps, *flags], timeout=85, capture_output=True,
    )
    if result.returncode != expected_status:
        raise RuntimeError(f"unexpected migration status: {result.returncode}: {result.stderr!r}")
    if expected_status:
        if result.stdout or (diagnostic and diagnostic not in result.stderr):
            raise RuntimeError(f"unexpected refusal: {result.stderr!r}")
        return None
    return json.loads(result.stdout)


def review(source, steps, target):
    return migrate(source, steps, "--review-copy", str(target))


def apply(source, steps, target, approval, **expect):
    return migrate(source, steps, "--apply-copy", str(target), "--approve-review", approval, **expect)


def assert_unchanged(path, before):
    if path.read_bytes() != before:
        raise RuntimeError(f"input changed: {path.name}")
    for ending in ("-journal", "-wal", "-shm"):
        if path.with_name(path.name + ending).exists():
            raise RuntimeError(f"unexpected SQLite sidecar for {path.name}")


def write_sql(directory, name, script):
    path = directory / name
    path.write_bytes(script)
    return str(path)


def verify_initial_copy(root):
    source = root / "initial.sqlite3"
    target = root / "first reviewed copy.sqlite3"
    with closing(sqlite3.connect(source)) as db:
        db.execute("VACUUM")
    original = source.read_bytes()
    insert = b"INSERT INTO notes VALUES (7);\n"
    first = ("--step", "2", "Create notes", write_sql(root, "create-notes.sql", FIRST))
    second = ("--step", "5", "Seed notes", write_sql(root, "seed-notes.sql", insert))
    plan = second + first
    expected = [{"version": "2", "name": "Create notes"}, {"version": "5", "name": "Seed notes"}]
    reviewed = review(source, plan, target)
    approval = reviewed["review_sha256"]
    assert reviewed["pending"] == expected and not target.exists()
    assert reviewed == review(source, first + second, target)
    checksums = [
        {"version": step["version"], "sha256": hashlib.sha256(sql).hexdigest()}
        for step, sql in zip(expected, (FIRST, insert))
    ]
    assert reviewed["pending_checksums"] == checksums
    assert "pending_checksums" not in migrate(source, plan)
    edited = insert + "-- Review only: café\n".encode("utf-8")
    Path(second[-1]).write_bytes(edited)
    revised = review(source, plan, target)
    assert revised["pending"] == expected
    assert revised["pending_checksums"] == [
        checksums[0], {"version": "5", "sha256": hashlib.sha256(edited).hexdigest()},
    ]
    assert revised["review_sha256"] != approval
    apply(source, plan, target, approval, expected_status=1,
          diagnostic=b"review no longer matches")
    assert not target.exists()
    approval = revised["review_sha256"]
    result = apply(source, plan, target, approval)
    assert result["applied"] == expected and "pending_checksums" not in result
    assert stat.S_IMODE(target.stat().st_mode) == 0o600
    assert migrate(target, plan)["pending"] == []
    with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT id FROM notes").fetchall() == [(7,)]
        assert db.execute("PRAGMA main.foreign_key_check").fetchall() == []
        assert db.execute("PRAGMA journal_mode").fetchone() == ("delete",)
        assert db.execute(
            "SELECT version, name, checksum FROM schema_migrations ORDER BY version"
        ).fetchall() == [(2, "Create notes", hashlib.sha256(FIRST).hexdigest()),
                         (5, "Seed notes", hashlib.sha256(edited).hexdigest())]
    copied = target.read_bytes()
    apply(source, plan, target, approval, expected_status=1, diagnostic=b"refusing to overwrite")
    assert_unchanged(target, copied)

    conflict = ("--step", "5", "Duplicate table",
                write_sql(root, "initial-conflict.sql", CONFLICT))
    failed_plan = first + conflict
    unpublished = root / "initial-unpublished.sqlite3"
    failed_review = review(source, failed_plan, unpublished)
    apply(source, failed_plan, unpublished, failed_review["review_sha256"],
          expected_status=1, diagnostic=b"migration 5 failed")
    assert not unpublished.exists()
    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("SELECT name FROM main.sqlite_schema").fetchall() == []
    assert_unchanged(source, original)

    legacy = root / "initial-legacy.sqlite3"
    with closing(sqlite3.connect(legacy)) as db:
        db.execute("CREATE TABLE legacy(id INTEGER)")
    before_legacy = legacy.read_bytes()
    migrate(legacy, plan, "--review-copy", str(unpublished), expected_status=1,
            diagnostic=b"schema_migrations")
    assert not unpublished.exists()
    assert_unchanged(legacy, before_legacy)


def verify_foreign_keys(root):
    sql = b"CREATE TABLE work_log(id INTEGER PRIMARY KEY);\n"
    plan = (
        "--step", "2", "First", write_sql(root, "fk-first.sql", FIRST),
        "--step", "5", "Create log", write_sql(root, "create-log.sql", sql),
    )
    for name, parent_exists in (("orphan", False), ("valid-parent", True)):
        source = root / f"{name}.sqlite3"
        destination = root / f"{name}-copy.sqlite3"
        seed(source)
        with closing(sqlite3.connect(source)) as db, db:
            # Simulate an ordinary legacy snapshot written without enforcement.
            db.execute("PRAGMA foreign_keys = OFF")
            db.execute("CREATE TABLE parent(id INTEGER PRIMARY KEY)")
            db.execute("CREATE TABLE child(id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parent(id))")
            if parent_exists:
                db.execute("INSERT INTO parent VALUES (?)", (1,))
            db.execute("INSERT INTO child VALUES (?, ?)", (7, 1))
            assert bool(db.execute("PRAGMA main.foreign_key_check").fetchall()) != parent_exists
        original = source.read_bytes()
        approved = review(source, plan, destination)["review_sha256"]
        if not parent_exists:
            apply(source, plan, destination, approved, expected_status=1,
                  diagnostic=b"migration copy has foreign-key violations")
            if destination.exists():
                raise RuntimeError("an orphaned migration copy was published")
        else:
            report = apply(source, plan, destination, approved)
            if report["applied"] != [{"version": "5", "name": "Create log"}]:
                raise RuntimeError(f"unexpected valid-copy report: {report!r}")
            with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
                assert db.execute("PRAGMA main.foreign_key_check").fetchall() == []
                assert db.execute("SELECT id, parent_id FROM child").fetchall() == [(7, 1)]
                assert db.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall() == [
                    (2, hashlib.sha256(FIRST).hexdigest()),
                    (5, hashlib.sha256(sql).hexdigest()),
                ]
                assert db.execute("SELECT id FROM work_log").fetchall() == []
        assert_unchanged(source, original)


def verify_quick_check(root):
    sql = b"ALTER TABLE notes ADD COLUMN stage TEXT NOT NULL DEFAULT 'reviewed';\n"
    plan = (
        "--step", "2", "First", write_sql(root, "check-first.sql", FIRST),
        "--step", "5", "Add stage", write_sql(root, "add-stage.sql", sql),
    )
    for stored_quantity in (1, -1):
        source = root / f"inventory-{stored_quantity}.sqlite3"
        target = root / f"inventory-{stored_quantity}-copy.sqlite3"
        seed(source)
        with closing(sqlite3.connect(source)) as db, db:
            db.execute("CREATE TABLE inventory(quantity INTEGER NOT NULL CHECK(quantity >= 0))")
            # An ordinary legacy import may contain out-of-domain data.
            db.execute("PRAGMA ignore_check_constraints = ON")
            db.execute("INSERT INTO inventory VALUES (?)", (stored_quantity,))
            db.execute("PRAGMA ignore_check_constraints = OFF")
        original = source.read_bytes()
        # Match the scratch runner's writable connection: a read-only SQLite
        # handle can omit CHECK evaluation even when it reports "ok".
        with closing(sqlite3.connect(source.as_uri() + "?mode=rw", uri=True)) as db:
            checked = db.execute("PRAGMA main.quick_check(1)").fetchall()
            assert (checked == [("ok",)]) == (stored_quantity == 1), checked
            assert db.execute("PRAGMA main.foreign_key_check").fetchall() == []
        approved = review(source, plan, target)["review_sha256"]
        if stored_quantity < 0:
            apply(source, plan, target, approved, expected_status=1,
                  diagnostic=b"migration copy did not pass SQLite quick_check")
            assert not target.exists()
        else:
            assert apply(source, plan, target, approved)["applied"] == [{"version": "5", "name": "Add stage"}]
            with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as db:
                assert db.execute("PRAGMA main.quick_check(1)").fetchall() == [("ok",)]
                assert db.execute("SELECT quantity FROM inventory").fetchall() == [(1,)]
                assert db.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall() == [
                    (2, hashlib.sha256(FIRST).hexdigest()),
                    (5, hashlib.sha256(sql).hexdigest()),
                ]
        assert_unchanged(source, original)


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-copy-check-") as directory:
        root = Path(directory)
        verify_initial_copy(root)
        source = root / "original.sqlite3"
        output = root / "reviewed result.sqlite3"
        alternate = root / "other.sqlite3"
        seed(source)
        original = source.read_bytes()
        existing = ("--step", "2", "First", write_sql(root, "first.sql", FIRST))
        file = write_sql(root, "next.sql", NEXT)
        pending = ("--step", "5", "Add note body", file)
        plan = existing + pending
        preview = review(source, plan, output)
        approved = preview["review_sha256"]
        if preview["pending"] != [{"version": "5", "name": "Add note body"}] or output.exists():
            raise RuntimeError("review did not report exactly one pending step without an output")
        assert preview["pending_checksums"] == [
            {"version": "5", "sha256": hashlib.sha256(NEXT).hexdigest()},
        ]
        if preview["source"] != str(source.resolve()) or preview["destination"] != str(output.resolve()):
            raise RuntimeError("review did not show the selected source and destination")
        if review(source, pending + existing, output) != preview:
            raise RuntimeError("review depends on CLI step order")

        expect_stale = {"expected_status": 1, "diagnostic": b"review no longer matches"}
        apply(source, plan, alternate, approved, **expect_stale)
        if alternate.exists():
            raise RuntimeError("a review was accepted for a different destination")
        alternate.write_bytes(original)
        apply(alternate, plan, output, approved, **expect_stale)
        assert_unchanged(alternate, original)
        changed_sql = Path(file)
        changed_sql.write_bytes(NEXT + b"-- Edited after review\n")
        apply(source, plan, output, approved, **expect_stale)
        changed_sql.write_bytes(NEXT)

        # Same ledger and pathname, but the inspected schema has changed.
        with closing(sqlite3.connect(source)) as connection, connection:
            connection.execute("CREATE TABLE extra(id INTEGER)")
        changed_source = source.read_bytes()
        apply(source, plan, output, approved, **expect_stale)
        assert_unchanged(source, changed_source)
        if output.exists():
            raise RuntimeError("stale input produced an output")
        source.write_bytes(original)

        # The destination can become unsuitable even with a current review.
        sidecar = output.with_name(output.name + "-wal")
        marker = b"existing destination companion"
        sidecar.write_bytes(marker)
        apply(source, plan, output, approved, expected_status=1, diagnostic=b"without sidecars")
        if output.exists() or sidecar.read_bytes() != marker:
            raise RuntimeError("apply changed a destination with an existing sidecar")
        assert_unchanged(source, original)
        sidecar.unlink()

        report = apply(source, plan, output, approved)
        if report["applied"] != [{"version": "5", "name": "Add note body"}]:
            raise RuntimeError(f"unexpected applied steps: {report!r}")
        output_bytes = output.read_bytes()
        if stat.S_IMODE(output.stat().st_mode) != 0o600:
            raise RuntimeError("the new disposable copy was not private")
        applied_rows(output, NEXT)
        if migrate(output, plan, "--exit-code-on-pending")["pending"]:
            raise RuntimeError("applied copy still has pending steps")
        apply(source, plan, output, approved, expected_status=1, diagnostic=b"refusing to overwrite")
        assert_unchanged(output, output_bytes)

        verify_second_copy(root, output, plan, approved)
        assert_unchanged(output, output_bytes)
        assert_unchanged(source, original)

        # A later failure must not publish the partially changed working copy.
        fail_out = root / "unpublished.sqlite3"
        failure = plan + (
            "--step", "8", "Conflicting table", write_sql(root, "conflict.sql", CONFLICT),
        )
        failure_review = review(source, failure, fail_out)["review_sha256"]
        apply(source, failure, fail_out, failure_review, expected_status=1, diagnostic=b"migration 8 failed")
        if fail_out.exists():
            raise RuntimeError("a failed migration published an output")
        assert_unchanged(source, original)
        verify_foreign_keys(root)
        verify_quick_check(root)
        if list(root.glob(".shanhai-migration-*")):
            raise RuntimeError("copy-only work left staging files")
        print("SQLite migration apply-copy: initial and existing ledger, drift and overwrite refused, foreign-key and quick_check results checked")


def verify_second_copy(root, source, first_plan, first_digest):
    destination = root / "second reviewed result.sqlite3"
    update = b"UPDATE notes SET body = 'copied again' WHERE id = 1;\n"
    plan = first_plan + (
        "--step", "8", "Update body", write_sql(root, "second.sql", update),
    )
    reviewed = review(source, plan, destination)
    expected_step = [{"version": "8", "name": "Update body"}]
    if reviewed["pending"] != expected_step or destination.exists():
        raise RuntimeError("second review did not identify exactly its new step")
    apply(source, plan, destination, first_digest, expected_status=1,
          diagnostic=b"review no longer matches")
    if destination.exists():
        raise RuntimeError("the first digest authorized a second copy")
    applied = apply(source, plan, destination, reviewed["review_sha256"])
    if applied["applied"] != expected_step or migrate(destination, plan)["pending"]:
        raise RuntimeError("second apply did not complete the reviewed plan")
    with closing(sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)) as db:
        rows = db.execute("SELECT id, body FROM notes").fetchall()
        ledger = db.execute(
            "SELECT version, checksum FROM schema_migrations ORDER BY version"
        ).fetchall()
    expected_ledger = [
        (version, hashlib.sha256(sql).hexdigest())
        for version, sql in ((2, FIRST), (5, NEXT), (8, update))
    ]
    if rows != [(1, "copied again")] or ledger != expected_ledger:
        raise RuntimeError("independent readback did not match the second reviewed copy")


def applied_rows(output, migration):
    with closing(sqlite3.connect(output.as_uri() + "?mode=ro", uri=True)) as result:
        journal = result.execute("PRAGMA journal_mode").fetchone()
        rows = result.execute("SELECT id, body FROM notes").fetchall()
        ledger = result.execute("SELECT version, checksum FROM schema_migrations ORDER BY version").fetchall()
    expected = [(2, hashlib.sha256(FIRST).hexdigest()), (5, hashlib.sha256(migration).hexdigest())]
    if journal != ("delete",) or rows != [(1, "copied")] or ledger != expected:
        raise RuntimeError(f"unexpected migrated copy: {journal!r}, {rows!r}, {ledger!r}")


if __name__ == "__main__":
    main()
