"""Verify a typed UNION ALL read with two independent SQLite selections."""

from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import tempfile


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-receipt-history-") as temporary:
        root = Path(temporary)
        database = root / "receipts.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE active_receipts (id INTEGER, label TEXT, team INTEGER) STRICT")
            db.execute("CREATE TABLE archive_receipts (receipt INTEGER, description TEXT, team INTEGER) STRICT")
            db.executemany("INSERT INTO active_receipts VALUES (?, ?, ?)", [
                (12, "older active", 7), (16, "handoff", 7), (17, "current", 7), (99, "other team", 8),
            ])
            db.executemany("INSERT INTO archive_receipts VALUES (?, ?, ?)", [
                (4, "settled", 7), (16, "handoff", 7), (98, "other team archive", 8),
            ])
        before = database.read_bytes()
        actual = subprocess.check_output(
            ["moon", "run", "examples/sqlite_receipt_history", "--target", "native",
             "--frozen", "--deny-warn", "--target-dir", str(root / "build"),
             "--", str(database)], cwd=source, timeout=45,
        )
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            active = db.execute(
                "SELECT id, label FROM active_receipts WHERE team=? ORDER BY id DESC LIMIT 2",
                (7,),
            ).fetchall()
            archive = db.execute(
                "SELECT receipt, description FROM archive_receipts WHERE team=?", (7,),
            ).fetchall()
        expected = sorted(active + archive)
        assert expected == [(4, "settled"), (16, "handoff"), (16, "handoff"), (17, "current")]
        assert actual == b"".join(f"{key},{label}\n".encode() for key, label in expected)
        assert database.read_bytes() == before
    print("SQLite receipt history preserves duplicates and matches independent selections")


if __name__ == "__main__":
    main()
