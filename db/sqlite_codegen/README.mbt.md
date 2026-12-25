# shanhai/db/sqlite_codegen

`render_table_source(conn, name, table~)` reads a SQLite 3.37+ catalog
and returns MoonBit source for a record, exact-tag row decoder, and
typed table factory. It executes read-only metadata queries with bound
parameters. It does not write files or run migrations.

Use one ordinary STRICT table in `main`. Discovery ignores same-name tables
in other schemas; a TEMP-only table is not eligible. The table needs one
nonnullable primary-key column:
a proven INTEGER rowid alias or a key explicitly reported as NOT NULL.
Column order follows the catalog. INT/INTEGER, REAL, TEXT and BLOB
are supported, including VIRTUAL and STORED generated non-key columns as read-only
projections, based on [SQLite's column metadata](https://sqlite.org/pragma.html#pragma_table_xinfo).
ANY and other hidden columns are not supported. The composite-key exception is described below.
Names follow the lowercase ASCII identifier restrictions of
`@schema_codegen.render_table_model_source`. The SQLite generator prepares
a quoted read of the inspected table without executing it. Generated SQLite
typed tables quote their validated identifiers, so lowercase names such as
`select` or `current_timestamp` work as column names rather than SQL
syntax. The same lowercase ASCII spelling restrictions still apply.
Raw shared SQL builders are unchanged.

The table and view generators use explicit labels for their catalog queries.
Changing the connection's result-column naming settings does not change
generated field types or nullability. The generator does not change those
settings for your own queries.

Generate against a stable schema. The generated factory uses the inspected
`main.<table>` name when it runs. Files generated before this change used
an unqualified name; regenerate them to get the explicit main-schema binding.
Native SQLite only; the declaration-only schema generator remains
available on Wasm. No PostgreSQL or MySQL introspection is implied.
A generated nullable REAL field represents SQL NULL as `None`, not NaN.
The SQLite binding path rejects a supplied NaN before a write can convert it
to NULL. Run `python3 -B examples/sqlite_model/verify_nan_binding.py` to
compile a freshly exported model and verify transaction rollback on NaN,
explicit NULL, finite and infinite REAL values through independent SQLite
readback.

SQLite's STRICT TEXT storage can still contain malformed UTF-8
from legacy imports or expressions. Generated models used through typed
`Table` methods or typed statements reject such text before invoking the
row decoder. The raw row accessors retain their lossy compatibility
behavior; use a BLOB projection for exact legacy bytes. Run
`python3 -B examples/sqlite_model/verify_legacy_text.py` to check independent
legacy file readback, rejection of malformed TEXT and rollback of atomic
typed RETURNING writes. Valid TEXT, including embedded NUL, and BLOB bytes
are retained.

Run the repository example:

```sh
moon run examples/sqlite_model/generate --target native
moon test examples/sqlite_model --target native
```

The [unified CLI](../../docs/DEVELOPMENT-LOOP.md#generate-a-model-from-a-local-sqlite-snapshot)
previews or exports a model from a stable local rollback-journal snapshot.
The CLI formats output with the installed `moonfmt` before previewing,
exporting, or checking it. The CLI resolves relative `PATH` and `MOON_HOME`
entries from the directory where you invoke it, before building in the
checkout. `--check FILE` compares the exact formatted bytes with an existing model
without updating it; exit status 3 means the files differ. If the source
changes during rendering or still has a journal sidecar at the end, the CLI
reports an input error instead of checking, printing or exporting stale output.
For unsupported table, column, or key shapes, the CLI names the relevant
schema item and suggests the supported shape; it does not emit a model.
The supplied row type name also must not be a reserved MoonBit type such as
`String` or `Int64`; the CLI refuses such names before exporting source.
For example, a table with `displayName` reports that exact label and asks for
a bare lowercase column name. The generator never rewrites catalog names:
if the declared table is `MixedNotes`, passing `--table mixednotes` still
rejects `main.MixedNotes` rather than silently generating a lowercase alias.
To adopt lowercase names, rehearse a rename on a
[reviewed migration copy](../../docs/DEVELOPMENT-LOOP.md#apply-to-a-new-disposable-copy-after-review)
before generating again.
Run `python3 examples/sqlite_model/verify.py` for the file-backed example:
Python creates a disposable database, invokes the CLI, and verifies the
original bytes and absence of sidecars before compiling the freshly emitted
source and writing through its typed table. A table named `select` with a
`current_timestamp` text column demonstrates actual generated CRUD returning
and persisting that column, not the clock. A same-name TEMP scratch table
does not change the rendered main model or receive its typed writes.
A generated STORED column is
read after its source column changes and cannot be assigned directly. The
fixture also generates a separate model for a STRICT `WITHOUT ROWID` table, binds its explicit primary key and blob
through `insert_get_atomic`, and checks `find` and persisted bytes. Use
`insert_get` or `insert_get_atomic` for such tables, not rowid-returning
`insert`. The verification also compiles a versioned model, reads it through
two SQLite connections, and shows that an ID-and-version guarded
`update_where` leaves the first writer's result intact when the second
uses a stale version. A second example composes two generated tables in one
`Pool::transaction` and verifies that a foreign-key constraint failure
rolls back the whole write when uncaught. A nested savepoint on the same
connection instead discards only the failed optional import, leaving
the required writes to commit. The CLI opens a private copy through
`Conn::open_read_only`. The direct example with no arguments still
uses its in-memory fixture by default.

Run `python3 examples/sqlite_model/verify_freshness.py` for an independent
SQLite fixture that checks the model before and after a reviewed copy-only
migration. It compares the regenerated file and verifies that a newly added
VIRTUAL column is read-only and recomputes after a typed update.

`python3 -B examples/sqlite_migrations/verify_schema_diff_underscore.py`
also exercises the additive schema-diff workflow with a leading-underscore
table name and a quoted leading-underscore column. The actual regenerated
model reads and updates the reviewed copy without renaming either identifier.

For a STRICT `WITHOUT ROWID` table with exactly two nonnullable ordinary
`INT` or `INTEGER` primary-key columns, the
same CLI emits `RowType::composite_table()` rather than `table_schema()`.
The factory constructs a SQLite `@db.Int64PairTable`. Supply both
`Int64` key values in the primary key's declared order, which can
differ from the projection order. Insert accepts the key separately from
non-key values, so omitted non-key columns still use SQLite defaults;
update and delete bind the complete key. Writes return SQLite's change
count, not a rowid. VIRTUAL and STORED non-key fields are decoded but excluded
from insert and update assignments. This does not alter the single-key factory or add
PostgreSQL/MySQL support.

Run `python3 -B examples/sqlite_model/verify_composite.py` for a
disposable `order_lines` schema with shared-key siblings, actual CLI
export and compiled typed CRUD, and independent SQLite readback.
The native package test also exercises both ordinary and computed-column
composite models, keeping primary-key rank distinct from projection order.

## Read models for views

`render_view_source` and CLI `generate --view NAME` emit only a row type
and its exact decoder for a named main-schema view. They do not create an
insert/update/delete factory or infer a key. Use ordinary bare lowercase
projection names and SQLite catalog types INT/INTEGER, REAL, TEXT or BLOB.
Where SQLite cannot report a supported type, the exporter refuses instead
of guessing. All fields are nullable because the view catalog does not
prove which rows can contain NULL. Query the generated decoder through
`Statement::all_typed` against the explicitly named view.

Because view exports create no typed table, their documented read path
uses the shared bare-name query builder. The exporter rejects output labels
that cannot prepare as bare names, and `null`, `current_date`,
`current_time`, and `current_timestamp`, which [SQLite parses as
literals](https://www.sqlite.org/syntax/literal-value.html) even if a column has
that name. Use an explicit source column alias, for example
`SELECT products."current_timestamp" AS recorded_at FROM products`.
Previously generated view models are not updated automatically; do not rely
on bare queries of these labels.

Run `python3 -B examples/sqlite_model/verify_view.py` for an actual CLI export,
literal-label refusal, aliased view consumption and independent SQLite
readback, including NULL vs empty blob.
The native package regression also checks exact emitted nullable fields
and confirms that no writable factory is generated.
