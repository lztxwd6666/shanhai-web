"""Verify a grouped validated update through a disposable SQLite file."""

from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import tempfile


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-review-queue-") as temporary:
        root = Path(temporary)
        database = root / "queue.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE review_queue (id INTEGER PRIMARY KEY, team INTEGER NOT NULL, "
                       "state TEXT NOT NULL, urgency INTEGER NOT NULL, reviewed_by TEXT) STRICT")
            db.executemany("INSERT INTO review_queue VALUES (?, ?, ?, ?, ?)", [
                (1, 7, "ready", 0, None), (2, 7, "new", 3, None),
                (3, 7, "new", 2, None), (4, 8, "ready", 4, None),
                (5, 7, "ready", 4, "Preexisting"),
            ])
        count = subprocess.check_output(
            ["moon", "run", "examples/sqlite_review_queue", "--target", "native",
             "--frozen", "--deny-warn", "--target-dir", str(root / "build"),
             "--", str(database)], cwd=source, timeout=45,
        )
        assert count == b"2\n"
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT id,reviewed_by FROM review_queue ORDER BY id").fetchall() == [
                (1, "Ari"), (2, "Ari"), (3, None), (4, None), (5, "Preexisting"),
            ]
    print("Grouped validated SQLite update matches exact independent readback")


if __name__ == "__main__":
    main()
