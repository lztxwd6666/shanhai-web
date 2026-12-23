"""Compile a CLI-generated SQLite view decoder and read its actual rows."""

from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-view-") as temporary:
        root = Path(temporary)
        database = root / "catalog.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE products(id INTEGER PRIMARY KEY, label TEXT, amount REAL, payload BLOB) STRICT")
            db.execute("CREATE VIEW catalog AS SELECT id AS product_id, label, amount, payload FROM products")
            db.executemany("INSERT INTO products VALUES (?, ?, ?, ?)", [
                (1, "Oak", 2.5, b"\x00\xff"), (2, None, 0.0, b""), (3, "Ash", None, None),
            ])
        before = database.read_bytes()
        copy = root / "source"
        shutil.copytree(source, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        package = copy / "examples/sqlite_model"
        generated = package / "catalog_view.mbt"
        cli = [sys.executable, "-B", "scripts/shanhai.py", "generate", "--sqlite", str(database),
               "--view", "catalog", "--name", "CatalogView"]
        assert not subprocess.check_output([*cli, "--output", str(generated)], cwd=copy, timeout=55)
        assert not subprocess.check_output([*cli, "--check", str(generated)], cwd=copy, timeout=55)
        assert not subprocess.check_output([*cli, "--diff", str(generated)], cwd=copy, timeout=55)
        assert b"table_schema()" not in generated.read_bytes()
        target = package / "catalog_view_test.mbt"
        shutil.copyfile(package / "catalog_view_test.mbt.in", target)
        subprocess.run(
            ["moon", "test", str(target.relative_to(copy)), "--target", "native", "--frozen", "--deny-warn"],
            cwd=copy, env=dict(os.environ, SHANHAI_SQLITE_MODEL_FIXTURE=str(database)), check=True, timeout=45,
        )
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT id,label,amount,payload FROM products ORDER BY id").fetchall() == [
                (1, "Oak", 2.5, b"\x00\xff"), (2, None, 0.0, b""), (3, "Ash", None, None),
            ]
        assert database.read_bytes() == before
        assert sorted(root.iterdir()) == sorted([database, copy])
    print("SQLite CLI view export/check compiled; typed reads match independent source rows")


if __name__ == "__main__":
    main()
