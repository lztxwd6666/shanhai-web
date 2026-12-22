"""Run a finite owned SQLite HTTP unit of work and independent readback."""

from contextlib import closing
import http.client
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile


def peer(addr):
    host, port = addr.split(":")
    assert host == "127.0.0.1"
    with closing(http.client.HTTPConnection(host, int(port), timeout=2)) as client:
        for method, path, expected in (
            ("GET", "/pool", b"0/0"),
            ("POST", "/reserve", b"reserved 1/0; bonus declined"),
            ("GET", "/pool", b"1/1"),
            ("POST", "/reserve", b"declined 1/0"),
            ("GET", "/pool", b"1/1"),
        ):
            client.request(method, path)
            response = client.getresponse()
            assert (response.version, response.status, response.read()) == (11, 200, expected)


def main():
    script = Path(__file__).resolve()
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-uow-") as temporary:
        root = Path(temporary)
        database = root / "inventory.sqlite3"
        with closing(sqlite3.connect(database)) as conn, conn:
            conn.execute("CREATE TABLE inventory (id INTEGER PRIMARY KEY, quantity INTEGER NOT NULL) STRICT")
            conn.execute("CREATE TABLE receipts (id INTEGER PRIMARY KEY, quantity INTEGER NOT NULL) STRICT")
            conn.execute("CREATE TABLE bonuses (quantity INTEGER NOT NULL) STRICT")
            conn.execute("INSERT INTO inventory VALUES (?, ?)", (1, 3))
        subprocess.run(
            ["moon", "run", "examples/sqlite_unit_of_work", "--target", "native",
             "--frozen", "--deny-warn", "--target-dir", str(root / "build"),
             "--", str(database), str(script)], cwd=script.parents[2], check=True, timeout=45,
        )
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
            assert conn.execute("SELECT id, quantity FROM inventory").fetchall() == [(1, 1)]
            assert conn.execute("SELECT id, quantity FROM receipts").fetchall() == [(1, 2)]
            assert conn.execute("SELECT quantity FROM bonuses").fetchall() == []
    print("SQLite HTTP reservation: explicit decisions, pool loan counts and independent readback passed")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--peer":
        peer(sys.argv[2])
    else:
        assert len(sys.argv) == 1
        main()
