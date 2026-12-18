# shanhai/db/sqlite_codegen

`render_table_source(conn, name, table~)` reads a SQLite 3.37+ catalog
and returns MoonBit source for a record, exact-tag row decoder, and
typed table factory. It executes read-only metadata queries with bound
parameters. It does not write files or run migrations.

Use one ordinary STRICT table in `main`, with no same-name table in
another schema. The table needs one nonnullable primary-key column:
a proven INTEGER rowid alias or a key explicitly reported as NOT NULL.
Column order follows the catalog. INT/INTEGER, REAL, TEXT and BLOB
are supported; ANY, generated/hidden columns and composite keys are not.
Names follow the lowercase ASCII identifier restrictions of
`@schema_codegen.render_table_model_source`.

Generate against a stable schema and use the output only with that same,
unshadowed schema. The generated factory uses an unqualified table name.
Native SQLite only; the declaration-only schema generator remains
available on Wasm. No PostgreSQL or MySQL introspection is implied.

Run the repository example:

```sh
moon run examples/sqlite_model/generate --target native
moon test examples/sqlite_model --target native
```

The [unified CLI](../../docs/DEVELOPMENT-LOOP.md#generate-a-model-from-a-local-sqlite-snapshot)
previews or exports a model from a stable local rollback-journal snapshot.
Run `python3 examples/sqlite_model/verify.py` for the file-backed example:
Python creates a disposable database, invokes the CLI, and verifies the
original bytes and absence of sidecars before compiling the freshly emitted
source and writing through its typed table. The CLI opens a private copy
through `Conn::open_read_only`. The direct example with no arguments still
uses its in-memory fixture by default.
