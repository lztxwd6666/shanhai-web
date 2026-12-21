"""Verify a reviewed reverse rename and forward replay on disposable SQLite copies."""

from contextlib import closing
import hashlib
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile

from verify import ROOT
from verify_copy import apply, assert_unchanged, migrate, review, write_sql

FIRST = b"CREATE TABLE notes(id INTEGER PRIMARY KEY, label TEXT NOT NULL) STRICT;\n"
RENAME = b"ALTER TABLE notes RENAME COLUMN label TO title;\n"
LATER = b"CREATE TABLE later(id INTEGER PRIMARY KEY);\n"


def readback(path, column):
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        assert [r[1] for r in db.execute("PRAGMA table_info(notes)")] == ["id", column]
        assert db.execute(f"SELECT id, {column} FROM notes").fetchall() == [(1, "Oak")]
        assert db.execute("PRAGMA journal_mode").fetchone() == ("delete",)
        return db.execute(
            "SELECT version, name, checksum, applied_at FROM schema_migrations ORDER BY version"
        ).fetchall()


def seed(source):
    row = (2, "Original label", hashlib.sha256(FIRST).hexdigest(), 123)
    with closing(sqlite3.connect(source)) as db, db:
        db.executescript(FIRST.decode())
        db.execute("INSERT INTO notes VALUES (?, ?)", (1, "Oak"))
        db.execute(
            "CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY, name TEXT NOT NULL, "
            "checksum TEXT NOT NULL, applied_at INTEGER NOT NULL)"
        )
        db.execute("INSERT INTO schema_migrations VALUES (?, ?, ?, ?)", row)
    return row


def generate(database, flag, model, status=0):
    before = database.read_bytes()
    result = subprocess.run(
        [sys.executable, "-B", str(ROOT / "scripts/shanhai.py"), "generate",
         "--sqlite", str(database), "--table", "notes", "--name", "Note", flag, str(model)],
        capture_output=True, timeout=85,
    )
    assert result.returncode == status and not result.stderr, (
        database.name, result.returncode, result.stderr,
    )
    assert_unchanged(database, before)
    return result.stdout


def verify_model_cycle(source, forward, reversed_copy, reapplied, model):
    generate(source, "--output", model)
    original = model.read_bytes()
    assert b"  field_label : String\n" in original
    assert generate(source, "--diff", model) == b""
    forward_diff = generate(forward, "--diff", model, status=3)
    assert b"\n-  field_label : String\n+  field_title : String\n" in forward_diff, forward_diff
    assert generate(reversed_copy, "--diff", model) == b""
    assert generate(reapplied, "--diff", model, status=3) == forward_diff
    assert model.read_bytes() == original


def reapply_rename(source, output, prefix, full_plan, first_ledger):
    rename = {"version": "5", "name": "Rename label"}
    reviewed = review(source, prefix, output)
    assert reviewed["pending"] == [rename] and not output.exists()
    assert reviewed["source"] == str(source) and reviewed["destination"] == str(output)
    report = apply(source, prefix, output, reviewed["review_sha256"])
    assert report["applied"] == [rename]
    assert stat.S_IMODE(output.stat().st_mode) == 0o600
    before_readback = output.read_bytes()
    ledger = readback(output, "title")
    assert len(ledger) == len(first_ledger) == 2
    assert ledger[0] == first_ledger[0]
    assert ledger[1][:3] == first_ledger[1][:3]
    assert migrate(output, prefix)["pending"] == []
    assert migrate(output, full_plan)["pending"] == [{"version": "8", "name": "Later"}]
    assert_unchanged(output, before_readback)


def refuse_multistatement_rename(root, source, initial):
    forward = root / "compound.sqlite3"
    output = root / "compound-reversed.sqlite3"
    sql = RENAME + b"CREATE INDEX notes_title_idx ON notes(title);\n"
    plan = initial + ("--step", "6", "Rename and index", write_sql(root, "compound.sql", sql))
    reviewed = review(source, plan, forward)
    assert apply(source, plan, forward, reviewed["review_sha256"])["applied"] == [
        {"version": "6", "name": "Rename and index"},
    ]
    before = forward.read_bytes()
    assert readback(forward, "title")[-1][:3] == (
        6, "Rename and index", hashlib.sha256(sql).hexdigest(),
    )
    with closing(sqlite3.connect(forward.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("PRAGMA index_info(notes_title_idx)").fetchall() == [(0, 1, "title")]
    migrate(
        forward, plan, "--review-copy", str(output), "--reverse-rename", "6", "notes", "title", "label",
        expected_status=1, diagnostic=b"single matching forward ALTER TABLE",
    )
    assert not output.exists()
    assert_unchanged(forward, before)


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-rename-rehearsal-") as temp:
        root = Path(temp)
        source = root / "original.sqlite3"
        forward = root / "forward.sqlite3"
        reversed_copy = root / "rehearsal.sqlite3"
        kept = seed(source)
        original_bytes = source.read_bytes()
        plan = (
            "--step", "2", "First", write_sql(root, "first.sql", FIRST),
            "--step", "5", "Rename label", write_sql(root, "rename.sql", RENAME),
        )
        prefix = plan
        forward_digest = review(source, prefix, forward)["review_sha256"]
        assert apply(source, plan, forward, forward_digest)["applied"] == [
            {"version": "5", "name": "Rename label"},
        ]
        forward_bytes = forward.read_bytes()
        forward_ledger = readback(forward, "title")
        assert forward_ledger[0] == kept
        assert forward_ledger[1][:3] == (5, "Rename label", hashlib.sha256(RENAME).hexdigest())
        plan += ("--step", "8", "Later", write_sql(root, "later.sql", LATER))
        reverse = ("--reverse-rename", "5", "notes", "title", "label")
        migrate(
            forward, plan, "--review-copy", str(reversed_copy),
            "--reverse-rename", "2", "notes", "title", "label",
            expected_status=1, diagnostic=b"latest verified migration",
        )
        checked = migrate(forward, plan, "--review-copy", str(reversed_copy), *reverse)
        operation = {
            "version": "5",
            "statement": 'ALTER TABLE main."notes" RENAME COLUMN "title" TO "label"',
        }
        assert not reversed_copy.exists() and checked["reversal"] == [operation]
        assert checked["source"] == str(forward) and checked["destination"] == str(reversed_copy)
        apply_args = ("--apply-copy", str(reversed_copy), "--approve-review")
        migrate(
            forward, plan, *apply_args, forward_digest, *reverse,
            expected_status=1, diagnostic=b"rename review no longer matches",
        )
        assert not reversed_copy.exists()
        edited = ("--reverse-rename", "5", "notes", "title", "caption")
        migrate(
            forward, plan, *apply_args, checked["review_sha256"], *edited,
            expected_status=1, diagnostic=b"rename review no longer matches",
        )
        assert not reversed_copy.exists()
        done = migrate(forward, plan, *apply_args, checked["review_sha256"], *reverse)
        assert done["reversed"] == [operation]
        assert stat.S_IMODE(reversed_copy.stat().st_mode) == 0o600
        reversed_bytes = reversed_copy.read_bytes()
        assert readback(reversed_copy, "label") == [kept]
        assert migrate(reversed_copy, plan)["pending"] == [
            {"version": "5", "name": "Rename label"},
            {"version": "8", "name": "Later"},
        ]
        reapplied = root / "reapplied.sqlite3"
        reapply_rename(reversed_copy, reapplied, prefix, plan, forward_ledger)
        verify_model_cycle(source, forward, reversed_copy, reapplied, root / "note.mbt")
        refuse_multistatement_rename(root, reversed_copy, prefix[:4])
        referenced = root / "referenced.sqlite3"
        referenced.write_bytes(forward_bytes)
        with closing(sqlite3.connect(referenced)) as db, db:
            db.execute(
                "CREATE TABLE audit(version INTEGER REFERENCES schema_migrations(version) "
                "ON DELETE CASCADE)"
            )
            db.execute("INSERT INTO audit VALUES (5)")
        referenced_bytes = referenced.read_bytes()
        rejected_copy = root / "must-not-exist.sqlite3"
        migrate(
            referenced, plan, "--review-copy", str(rejected_copy), *reverse,
            expected_status=1, diagnostic=b"referenced migration ledger",
        )
        assert not rejected_copy.exists()
        assert_unchanged(referenced, referenced_bytes)
        assert_unchanged(source, original_bytes)
        assert_unchanged(forward, forward_bytes)
        assert_unchanged(reversed_copy, reversed_bytes)
        print("SQLite rename rehearsal: reversed and reapplied; model diff follows schema; unrelated step still pending")


if __name__ == "__main__":
    main()
