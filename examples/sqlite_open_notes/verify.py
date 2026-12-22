"""Check an actual MoonBit grouped report against independent SQLite SQL."""

from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import tempfile


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-open-notes-") as temporary:
        root = Path(temporary)
        database = root / "notes.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE projects (id INTEGER PRIMARY KEY, name TEXT, team INTEGER) STRICT")
            db.execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, project_id INTEGER, state TEXT) STRICT")
            db.executemany("INSERT INTO projects VALUES (?, ?, ?)", [
                (1, "Orchard", 7), (2, "Closed only", 7), (3, "No notes", 7), (4, "Other team", 8),
            ])
            db.executemany("INSERT INTO notes VALUES (?, ?, ?)", [
                (1, 1, "open"), (2, 1, "closed"), (3, 1, "open"), (4, 2, "closed"), (5, 4, "open"),
            ])
        before = database.read_bytes()
        actual = subprocess.check_output(
            ["moon", "run", "examples/sqlite_open_notes", "--target", "native",
             "--frozen", "--deny-warn", "--target-dir", str(root / "build"),
             "--", str(database)], cwd=source, timeout=45,
        )
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            oracle = db.execute(
                "SELECT p.id, p.name, (SELECT COUNT(*) FROM notes n "
                "WHERE n.project_id=p.id AND n.state=?) FROM projects p "
                "WHERE p.team=? ORDER BY p.id", ("open", 7),
            ).fetchall()
        assert oracle == [(1, "Orchard", 2), (2, "Closed only", 0), (3, "No notes", 0)]
        assert actual == b"".join(f"{key},{name},{count}\n".encode() for key, name, count in oracle)
        assert database.read_bytes() == before
    print("SQLite grouped open-notes report matches independent correlated counts")


if __name__ == "__main__":
    main()
