"""Compile the CLI-exported model against a Python-created disposable SQLite file."""

import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def export_model(command, copy, env, table, model, source, *, with_test=True):
    package = copy / "examples/sqlite_model"
    output = package / f"{source}.mbt"
    result = subprocess.run(
        [*command[:-4], "--table", table, "--name", model,
         "--output", str(output)],
        cwd=copy, env=env, capture_output=True, check=True, timeout=50,
    )
    if result.stdout or f'name="main.{table}"'.encode() not in output.read_bytes():
        raise RuntimeError(f"{model} must export silently with its inspected main schema")
    # This test names the freshly exported type, so enable it only in the copy.
    if with_test:
        shutil.copyfile(package / f"{source}_test.mbt.in", package / f"{source}_test.mbt")


def check_schema_refusals(command, copy, env):
    output = copy / "examples/sqlite_model/rejected_model.mbt"
    cases = (
        ("flexible_notes", "UnsupportedColumn", '"payload" must be an ordinary or VIRTUAL/STORED generated'),
        ("keyless_notes", "UnsupportedKey", "exactly one supported non-null primary-key column"),
        ("mixed_notes", "InvalidColumn", '"displayName"; use a bare lowercase ASCII column name'),
        ("numeric_notes", "InvalidColumn", '"123note"; use a bare lowercase ASCII column name'),
        ("MixedNotes", "InvalidTable", '"main.MixedNotes"; use a bare lowercase ASCII table name'),
        ("mixednotes", "InvalidTable", '"main.MixedNotes"; use a bare lowercase ASCII table name'),
        ("NOTES", "InvalidTable", '"main.NOTES"; use a bare lowercase ASCII table name'),
    )
    for table, category, hint in cases:
        result = subprocess.run(
            [*command[:-4], "--table", table, "--name", "RejectedNote", "--output", str(output)],
            cwd=copy, env=env, capture_output=True, text=True, timeout=50,
        )
        if (result.returncode != 1 or result.stdout or output.exists()
                or category not in result.stderr or hint not in result.stderr):
            raise RuntimeError(f"expected actionable {category} guidance for {table}: {result.stderr!r}")


def check_reserved_row_names(command, copy, env):
    output = copy / "examples/sqlite_model/rejected_model.mbt"
    for name in ("String", "Int64", "Error", "FuncRef"):
        result = subprocess.run(
            [*command[:-4], "--table", "notes", "--name", name, "--output", str(output)],
            cwd=copy, env=env, capture_output=True, text=True, timeout=50,
        )
        if (result.returncode != 1 or result.stdout or output.exists()
                or f'invalid row type name "{name}"' not in result.stderr
                or "not a reserved MoonBit type name" not in result.stderr):
            raise RuntimeError(f"expected reserved row type refusal for {name}: {result.stderr!r}")


def main():
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-model-") as temp:
        path = Path(temp) / "notes.sqlite3"
        with sqlite3.connect(path) as conn:
            conn.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL DEFAULT 'draft', payload BLOB DEFAULT X'') STRICT")
            conn.execute("INSERT INTO notes(body) VALUES (?)", ("from python",))
            conn.execute("CREATE TABLE keyed_notes (id INTEGER PRIMARY KEY ON CONFLICT REPLACE, "
                         "body TEXT NOT NULL, payload BLOB) STRICT, WITHOUT ROWID")
            conn.execute("INSERT INTO keyed_notes VALUES (?, ?, ?)", (72, "retain", b"\x10\x80"))
            conn.execute('CREATE TABLE "select" (id INTEGER PRIMARY KEY, "where" TEXT, '
                         'current_timestamp TEXT) STRICT')
            conn.execute('INSERT INTO "select"("where", "current_timestamp") VALUES (?, ?)',
                         ("valid SQLite", "recorded by app"))
            conn.execute("CREATE TABLE flexible_notes (id INTEGER PRIMARY KEY, payload ANY) STRICT")
            conn.execute("CREATE TABLE keyless_notes (body TEXT NOT NULL) STRICT")
            conn.execute("CREATE TABLE mixed_notes (id INTEGER PRIMARY KEY, displayName TEXT NOT NULL) STRICT")
            conn.execute("INSERT INTO mixed_notes VALUES (?, ?)", (1, "Existing name"))
            conn.execute("CREATE TABLE MixedNotes (id INTEGER PRIMARY KEY) STRICT")
            conn.execute('CREATE TABLE numeric_notes (id INTEGER PRIMARY KEY, "123note" TEXT) STRICT')
            conn.execute("CREATE TABLE revision_notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 0) STRICT")
            conn.execute("INSERT INTO revision_notes(id, body) VALUES (?, ?)", (1, "initial"))
            conn.execute("INSERT INTO revision_notes VALUES (?, ?, ?)", (10, "first row", 4))
            conn.execute("CREATE TABLE stored_notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL, size INT AS (length(body)) STORED NOT NULL) STRICT")
            conn.execute("CREATE TABLE projects (id INTEGER PRIMARY KEY, name TEXT NOT NULL) STRICT")
            conn.execute("CREATE TABLE project_notes (id INTEGER PRIMARY KEY, "
                         "project_id INTEGER NOT NULL REFERENCES projects(id), body TEXT NOT NULL) STRICT")
            conn.execute("CREATE TABLE scored_notes (id INTEGER PRIMARY KEY, "
                         "body TEXT NOT NULL, score INTEGER NOT NULL DEFAULT 0) STRICT")
            conn.execute("CREATE TRIGGER derive_note_score AFTER INSERT ON scored_notes "
                         "BEGIN UPDATE scored_notes SET score=length(NEW.body) "
                         "WHERE id=NEW.id; END")
        conn.close()
        original = path.read_bytes()
        copy = Path(temp) / "source"
        shutil.copytree(root, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        env = dict(os.environ, SHANHAI_SQLITE_MODEL_FIXTURE=str(path))
        command = [
            sys.executable, "-B", "scripts/shanhai.py", "generate", "--sqlite", str(path),
            "--table", "notes", "--name", "Note",
        ]
        check_schema_refusals(command, copy, env)
        check_reserved_row_names(command, copy, env)
        if path.read_bytes() != original or any(
            Path(str(path) + suffix).exists() for suffix in ("-wal", "-shm", "-journal")
        ):
            raise RuntimeError("refusing an unsupported schema mutated the SQLite fixture")
        output = copy / "examples/sqlite_model/note.mbt"
        previous_source = output.read_bytes()
        refused = subprocess.run(
            [*command, "--output", str(output)], cwd=copy, env=env,
            capture_output=True, timeout=5,
        )
        if refused.returncode != 1 or refused.stdout or b"refusing to overwrite" not in refused.stderr:
            raise RuntimeError("generation did not refuse the existing source file")
        if output.read_bytes() != previous_source:
            raise RuntimeError("generation changed the existing source file")
        generated = subprocess.check_output(command, cwd=copy, env=env, timeout=50)
        if not generated.startswith(b"///|\npub(all) struct Note {\n"):
            raise RuntimeError("preview did not emit the requested MoonBit record")
        if b'name="main.notes"' not in generated:
            raise RuntimeError("generated model did not retain the inspected main schema")
        # The same main catalog must render identically with a TEMP scratch table.
        subprocess.run(
            ["moon", "test", "examples/sqlite_model/generate", "--target", "native",
             "--frozen", "--deny-warn", "-F", "*scratch table*"],
            cwd=copy, env=env, check=True, timeout=50,
        )
        # Replace only the bundled fixture in the disposable source checkout.
        output.unlink()
        exported = subprocess.run(
            [*command, "--output", str(output)], cwd=copy, env=env,
            capture_output=True, check=True, timeout=50,
        )
        if exported.stdout or output.read_bytes() != generated:
            raise RuntimeError("file export must be silent and match preview bytes")
        subprocess.run(
            [*command, "--check", str(output)], cwd=copy, env=env,
            capture_output=True, check=True, timeout=50,
        )
        export_model(command, copy, env, "select", "QuotedNote", "quoted_note")
        export_model(command, copy, env, "keyed_notes", "KeyedNote", "keyed_note")
        export_model(command, copy, env, "revision_notes", "RevisionNote", "revision_note")
        export_model(command, copy, env, "scored_notes", "ScoredNote", "scored_note")
        export_model(command, copy, env, "stored_notes", "StoredNote", "stored_note")
        export_model(command, copy, env, "projects", "Project", "project", with_test=False)
        export_model(command, copy, env, "project_notes", "ProjectNote", "project_note")
        if path.read_bytes() != original or any(
            Path(str(path) + ending).exists() for ending in ("-wal", "-shm", "-journal")
        ):
            raise RuntimeError("generation changed the SQLite fixture or added a sidecar")
        subprocess.run(
            ["moon", "test", "examples/sqlite_model/note_test.mbt", "--target",
             "native", "--frozen", "--deny-warn", "-F", "*external disposable fixture*"],
            cwd=copy, env=env, check=True,
        )
        for test in (
            "quoted_note_test.mbt", "keyed_note_test.mbt", "revision_note_test.mbt", "scored_note_test.mbt",
            "stored_note_test.mbt", "project_note_test.mbt",
        ):
            subprocess.run(
                ["moon", "test", f"examples/sqlite_model/{test}", "--target",
                 "native", "--frozen", "--deny-warn"],
                cwd=copy, env=env, check=True, timeout=50,
            )
        with sqlite3.connect(path) as conn:
            keyed_rows = conn.execute("SELECT id, body, payload FROM keyed_notes ORDER BY id").fetchall()
            keyed_shape = conn.execute(
                "SELECT wr, strict FROM pragma_table_list(?) WHERE schema = 'main'",
                ("keyed_notes",),
            ).fetchall()
            rows = conn.execute("SELECT id, body, payload FROM notes ORDER BY id").fetchall()
            revision_rows = conn.execute("SELECT id, body, version FROM revision_notes ORDER BY id").fetchall()
            stored_rows = conn.execute("SELECT id, body, size FROM stored_notes").fetchall()
            scored_rows = conn.execute("SELECT body, score FROM scored_notes ORDER BY id").fetchall()
            revision_journal = conn.execute("PRAGMA main.journal_mode").fetchone()
            projects = conn.execute("SELECT name FROM projects ORDER BY id").fetchall()
            project_notes = conn.execute(
                "SELECT projects.name, project_notes.body FROM project_notes "
                "JOIN projects ON projects.id = project_notes.project_id ORDER BY project_notes.id"
            ).fetchall()
            relation_rows = conn.execute(
                "SELECT p.name, n.body FROM projects AS p "
                "LEFT JOIN project_notes AS n ON p.id = n.project_id "
                "WHERE p.name IN (?, ?) ORDER BY p.id, n.id", ("Unassigned", "Orchard"),
            ).fetchall()
            project_fk_errors = conn.execute("PRAGMA foreign_key_check(project_notes)").fetchall()
            quoted_rows = conn.execute(
                'SELECT id, "where", "current_timestamp" FROM "select"').fetchall()
        conn.close()
        if rows != [
            (1, "from python", b""),
            (2, "from moonbit revised", b"\x00\xff"),
            (3, "draft", b""),
            (4, "explicit null", None),
            (5, "explicit empty", b""),
        ]:
            raise RuntimeError(f"unexpected persisted rows: {rows!r}")
        if quoted_rows != [(1, "updated", "recorded after edit")]:
            raise RuntimeError(f"generated keyword model did not persist exact values: {quoted_rows!r}")
        if keyed_shape != [(1, 1)] or keyed_rows != [
            (72, "updated", b"\x10\x80"),
            (74, "batch first", b"\x00\xff"),
            (75, "batch second", b""),
        ]:
            raise RuntimeError(f"unexpected STRICT WITHOUT ROWID result: {keyed_shape!r}, {keyed_rows!r}")
        if revision_rows != [(1, "winning write", 1), (10, "first row", 4), (11, "second row", 4)]:
            raise RuntimeError(f"unexpected revision or snapshot result: {revision_rows!r}")
        if stored_rows != [(1, "updated", 7)]:
            raise RuntimeError(f"unexpected persisted STORED column: {stored_rows!r}")
        if scored_rows != [("ready", 5)]:
            raise RuntimeError(f"unexpected post-trigger transaction result: {scored_rows!r}")
        required_notes = [("Orchard", "Water on Monday"), ("Orchard", "Prune on Tuesday")]
        if (projects != [("Orchard",), ("Unassigned",), ("Other project",)]
                or project_notes != required_notes + [("Other project", "Not part of the requested set")]
                or relation_rows != required_notes + [("Unassigned", None)]
                or project_fk_errors):
            raise RuntimeError(f"unexpected two-model transaction or relation: {projects!r}, {project_notes!r}, {relation_rows!r}, {project_fk_errors!r}")
        if revision_journal != ("wal",):
            raise RuntimeError(f"expected WAL for the interleaved reader and writer: {revision_journal!r}")
        print("CLI exports compiled; main-schema scratch isolation, rowid, WITHOUT ROWID strict batch, guarded revision, read snapshot, STORED readback, post-trigger and two-model transactions with a savepoint and one-query typed relation loading passed; schema refusals diagnosed")


if __name__ == "__main__":
    main()
