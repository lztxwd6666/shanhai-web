"""Compile a real CLI-exported SQLite composite model and verify persisted CRUD."""

from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

from verify import export_model


def main():
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-composite-model-") as temporary:
        scratch = Path(temporary)
        database = scratch / "orders.sqlite3"
        with closing(sqlite3.connect(database)) as conn:
            conn.execute("CREATE TABLE order_lines (line_no INTEGER, order_id INTEGER, "
                         "body TEXT NOT NULL DEFAULT 'draft', "
                         "quantity INTEGER NOT NULL DEFAULT 2, unit_price INTEGER NOT NULL DEFAULT 125, "
                         "extended_price INTEGER GENERATED ALWAYS AS (quantity * unit_price) STORED NOT NULL, "
                         "remaining_budget INTEGER GENERATED ALWAYS AS (1000 - extended_price) VIRTUAL NOT NULL, "
                         "PRIMARY KEY(order_id, line_no)) STRICT, WITHOUT ROWID")
        original = database.read_bytes()
        copy = scratch / "source"
        shutil.copytree(root, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        env = dict(os.environ, SHANHAI_SQLITE_MODEL_FIXTURE=str(database))
        command = [sys.executable, "-B", "scripts/shanhai.py", "generate", "--sqlite",
                   str(database), "--table", "order_lines", "--name", "OrderLine"]
        export_model(command, copy, env, "order_lines", "OrderLine", "order_line")
        assert database.read_bytes() == original
        assert sorted(scratch.iterdir()) == sorted([database, copy])
        subprocess.run(
            ["moon", "test", "examples/sqlite_model/order_line_test.mbt", "--target",
             "native", "--frozen", "--deny-warn"], cwd=copy, env=env, check=True, timeout=50,
        )
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
            rows = conn.execute(
                "SELECT order_id, line_no, body, quantity, extended_price, remaining_budget FROM order_lines ORDER BY order_id, line_no"
            ).fetchall()
            ranks = conn.execute(
                "SELECT name, pk FROM pragma_table_xinfo(?) WHERE pk>0 ORDER BY pk",
                ("order_lines",),
            ).fetchall()
        assert ranks == [("order_id", 1), ("line_no", 2)]
        assert rows == [(7, 2, "updated", 3, 375, 625), (8, 1, "other", 2, 250, 750)]
        print("SQLite CLI composite export compiled; independent ordered key and CRUD readback passed")


if __name__ == "__main__":
    main()
