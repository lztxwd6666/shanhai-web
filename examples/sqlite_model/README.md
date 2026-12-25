# SQLite typed models

This example shows the SQLite-only model generator and the models it emits. It
uses `@sqlite_codegen.render_table_source` for STRICT tables and
`render_view_source` for read-only views. The same generator is available from
`scripts/shanhai.py generate` and from the `generate` helper in this directory.

Print the model for a small in-memory notes table:

```sh
moon run examples/sqlite_model/generate --target native
```

Run the local unit tests:

```sh
moon test examples/sqlite_model --target native
```

The generated `Note` schema is declared in `note.mbt`, and the remaining
`*.mbt.in` files are test templates copied into a temporary package by the
verification scripts below. Those scripts create disposable SQLite files with
Python, run the CLI or generator against them, compile the output and read the
database back independently.

## Verification scripts

Run these from the repository root:

```sh
python3 -B examples/sqlite_model/verify.py
python3 -B examples/sqlite_model/verify_composite.py
python3 -B examples/sqlite_model/verify_freshness.py
python3 -B examples/sqlite_model/verify_legacy_text.py
python3 -B examples/sqlite_model/verify_nan_binding.py
python3 -B examples/sqlite_model/verify_pool_open.py
python3 -B examples/sqlite_model/verify_snapshot_refusal.py
python3 -B examples/sqlite_model/verify_view.py
```

What each one covers:

- `verify.py`: exports a table model with the CLI, compiles it unchanged and
  exercises persisted inserts, reads, updates and deletes. It also checks that
  unsupported column, key and naming shapes are rejected.
- `verify_composite.py`: exports a `composite_table()` factory for a STRICT
  `WITHOUT ROWID` table with two non-nullable integer primary-key columns.
  Generated STORED and VIRTUAL columns are readable but cannot be assigned.
- `verify_freshness.py`: exports a model, checks `--check` and `--diff`, then
  rehearses a schema migration and confirms that the old model is reported as
  stale without being modified on a failed check. It also compiles and tests
  the regenerated model.
- `verify_legacy_text.py`: seeds a table containing a legacy TEXT value with
  invalid UTF-8 bytes, then checks that generated lookups, lists and typed
  RETURNING writes raise `Decode` without replacing the bytes or committing
  the writes. Valid text and BLOB values still decode exactly.
- `verify_nan_binding.py`: checks that a nullable SQLite `REAL` rejects NaN in
  a transaction while NULL, ordinary values and infinities are stored.
- `verify_pool_open.py`: runs as a nonprivileged file owner. It checks that a
  reader-blocked WAL database and a temporarily read-only file are refused
  without occupying a pool slot, then verifies same-pool retry and independent
  SQLite readback.
- `verify_snapshot_refusal.py`: checks that a closed WAL snapshot is refused
  in place without changing it or creating sidecars. A separate SQLite backup
  copy converted to rollback-journal mode is exported and checked.
- `verify_view.py`: exports a read-only view decoder and reads nullable rows
  from a real SQLite view.

These checks need MoonBit, `python3` and the system SQLite shared library. They
only touch temporary databases created by the scripts.
