"""Compare one conditional aggregate report with independent SQLite counts."""
from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import tempfile


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-job-counts-") as temporary:
        root = Path(temporary)
        database = root / "jobs.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE jobs(id INTEGER PRIMARY KEY, team INTEGER, state TEXT, due INTEGER) STRICT")
            db.executemany("INSERT INTO jobs VALUES (?, ?, ?, ?)", [
                (1, 7, "open", 5), (2, 7, "open", 12), (3, 7, "closed", 4),
                (4, 7, None, 2), (5, 8, "open", 1),
            ])
        before = database.read_bytes()
        actual = subprocess.check_output([
            "moon", "run", "examples/sqlite_job_counts", "--target", "native",
            "--frozen", "--deny-warn", "--target-dir", str(root / "build"),
            "--", str(database),
        ], cwd=source, timeout=45)
        expected = []
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            for team in (7, 9):
                total = db.execute("SELECT COUNT(*) FROM jobs WHERE team=?", (team,)).fetchone()[0]
                opened = db.execute("SELECT COUNT(*) FROM jobs WHERE team=? AND state=?", (team, "open")).fetchone()[0]
                overdue = db.execute("SELECT COUNT(*) FROM jobs WHERE team=? AND state=? AND due<?", (team, "open", 10)).fetchone()[0]
                expected.append((team, total, opened, overdue))
        assert expected == [(7, 4, 2, 1), (9, 0, 0, 0)]
        assert actual == b"".join((",".join(map(str, row)) + "\n").encode() for row in expected)
        assert database.read_bytes() == before
    print("SQLite conditional job counts match independent queries for populated and empty teams")


if __name__ == "__main__":
    main()
