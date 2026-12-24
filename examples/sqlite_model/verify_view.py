"""Compile a CLI-generated SQLite view decoder and read its actual rows."""

from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def rejects_literal(copy, database, mode, relation, output):
    result = subprocess.run(
        [sys.executable, "-B", "scripts/shanhai.py", "generate", "--sqlite", str(database),
         mode, relation, "--name", "InvalidProjection", "--output", str(output)],
        cwd=copy, capture_output=True, timeout=55,
    )
    assert result.returncode == 1 and not result.stdout and not output.exists(), (mode, result)
    assert b'UnsupportedColumn: "current_timestamp"' in result.stderr and b"SQLite literal" in result.stderr


def main():
    source = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-view-") as temporary:
        root = Path(temporary)
        database = root / "catalog.sqlite3"
        with closing(sqlite3.connect(database)) as db, db:
            db.execute("CREATE TABLE products(id INTEGER PRIMARY KEY, current_timestamp TEXT, "
                       "amount REAL, payload BLOB, category TEXT NOT NULL DEFAULT 'stock') STRICT")
            db.execute("CREATE VIEW raw_catalog AS SELECT id, products.current_timestamp FROM products")
            db.execute("CREATE VIEW catalog AS SELECT id AS product_id, "
                       "products.current_timestamp AS label, amount, payload FROM products")
            db.executemany('INSERT INTO products(id, "current_timestamp", amount, payload) VALUES (?, ?, ?, ?)', [
                (1, "Oak", 2.5, b"\x00\xff"), (2, None, 0.0, b""), (3, "Ash", None, None),
            ])
            bare, stored = db.execute(
                'SELECT current_timestamp, products."current_timestamp" FROM products WHERE id = 1'
            ).fetchone()
            assert stored == "Oak" and bare != stored
        before = database.read_bytes()
        copy = root / "source"
        shutil.copytree(source, copy, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        subprocess.run(
            ["moon", "test", "db/sqlite_codegen/catalog_labels_test.mbt", "--target", "native", "--frozen",
             "--deny-warn"], cwd=copy, env=dict(os.environ, SHANHAI_SQLITE_CATALOG_LABELS_FIXTURE=str(database)),
            check=True, timeout=45,
        )
        package = copy / "examples/sqlite_model"
        generated = package / "catalog_view.mbt"
        rejects_literal(copy, database, "--view", "raw_catalog", package / "bad_view.mbt")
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
            rows = db.execute(
                'SELECT id, products."current_timestamp", amount, payload FROM products ORDER BY id'
            ).fetchall()
            assert rows == [
                (1, "Oak", 2.5, b"\x00\xff"), (2, None, 0.0, b""), (3, "Ash", None, None),
            ]
        assert database.read_bytes() == before
        assert sorted(root.iterdir()) == sorted([database, copy])
    print("SQLite CLI refused literal view labels; compiled aliased view read the independently stored values")


if __name__ == "__main__":
    main()
