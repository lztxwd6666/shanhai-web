# Composite primary keys — design note (T07)

Status: **partially implemented for SQLite only.** SQLite supports generated
two-integer composite-key models through `@db.Int64PairTable` and the
`composite_table()` codegen factory for STRICT `WITHOUT ROWID` tables with
exactly two non-nullable integer primary-key columns. General composite-key
APIs, and composite keys for PostgreSQL and MySQL/MariaDB, are not implemented.
The proposal below is kept as the original design record; where it differs from
the shipped SQLite API, the code and [DATABASE.md](DATABASE.md) are
authoritative.

## Problem

`@db.TableSchema[T]` and the three typed table handles (`@db.Table`,
`@postgres.PgTable`, `@mysql.Table`) declare a single `id_column` string.
`find`, `update`, `delete`, `upsert`, `insert_get_atomic`, and batch update
builders take one scalar key, and `@db/schema_codegen` rejects composite
primary keys (`InvalidKey`). A production schema using `(tenant_id, id)` cannot
use typed tables without widening one column or writing raw SQL.

## Compatibility decision

**Keep every existing single-key API unchanged.** Add a separate explicit
composite-key path:

- A new declaration constructor (working name `TableSchema::with_key_columns`
  or `CompositeKeyTableSchema`) takes an ordered, non-empty `key_columns :
  Array[String]`; each column must be declared nonnullable and identifiers are
  validated with the existing portable rules. Single-key schemas stay on
  `id_column` and retain their current SQL and behavior.
- Handles expose composite operations with an explicit key tuple/struct rather
  than overloading one-key methods with a dynamic array. Proposed methods:
  `find_by_key`, `update_by_key`, `delete_by_key`, `upsert_by_key`, and
  `exists_by_key`; generated code calls these with positional key values in
  declared order.
- `insert_get_atomic` and `RETURNING`-based helpers stay single-key in 1.x
  unless a backend returns all key columns; where unsupported they must return
  an explicit typed error, never guess a key from row order.
- `schema_codegen` emits composite declarations only after the key columns and
  references are inspected; composite-key introspection for PostgreSQL/MySQL
  stays explicit and reports unsupported shapes as typed errors rather than
  dropping columns.

No query DSL, foreign-key graph, or automatic key inference is added. Existing
single-key persistence formats and SQL parameter ordering remain identical.

## Required semantics

1. **Ordering and identity:** key column order is the declaration order; SQL
   predicate order is deterministic; duplicate key column names or a missing
   declared column are rejected at declaration with typed errors.
2. **NULL and types:** key columns are nonnullable in declarations and checked
   on writes; explicit JSON/text NULL for a key is rejected before sending SQL.
   Values use the existing backend parameter encoders, including exact
   text/decimal handling documented in `docs/DATABASE.md`.
3. **Update/delete counts:** guarded updates return the same backend change
   count rules as `update_where` (SQLite change count, MySQL changed rows,
   PostgreSQL matched/returned rules); zero matches never performs an
   unintended insert.
4. **Upsert:** conflict target names the full ordered key tuple. Backend
   behavior differences for changed vs unchanged rows remain documented in the
   capability matrix.
5. **Transactions and pools:** composite operations honor the existing
   transaction/rollback rules (`PgTable` async, SQLite savepoints, MySQL
   non-nested transactions) and do not add hidden retries.
6. **Codegen freshness:** generated composite models compile with
   `moon check --target native --deny-warn`, stay byte-stable under `moon fmt`,
   participate in freshness checks, and refuse unknown/unsupported key shapes.
7. **Bounded inputs:** key tuple arity is bounded (for example at most 8
   columns) and SQL predicates remain parameterized; identifier validation
   rejects quoting/control characters.

## Acceptance targets

- Unit vectors for declaration validation (duplicate, missing, nongeneric
  arity, identifier, multi-column ordering) and typed error reporting.
- Three-backend live round trips on disposable SQLite 3.45, PostgreSQL 16, and
  MariaDB 10.11: create a composite-key table, insert, `find_by_key` success
  and miss, guarded update/delete counts, upsert conflict on part of the key
  versus full key, NULL rejection, and transaction rollback leaving no row.
- Independent client readback (Python SQLite / psql / mysql client, or the
  existing loopback fixtures) verifying exact stored values and affected counts.
- Codegen tests: emitted source compiles and formats byte-stably; unsupported
  generated/expression/composite-reference shapes fail explicitly.
- Documentation (`docs/DATABASE.md` capability matrix, package READMEs,
  `CHANGELOG.md`, `ROADMAP.md`) and full native/wasm/release gates pass.

## Open questions to decide before implementation

1. Whether composite operations take an `Array[@db.Value]` plus arity check or
   a generated key record type; a record type is safer for typed models but
   needs codegen ownership rules.
2. Whether SQLite/PostgreSQL/MySQL codegen is in scope for the same release or
   PostgreSQL/MySQL introspection follows after the core SQLite path.
3. Whether a composite key may overlap the column list differently than
   single-key schemas (it should be required to be projected or explicitly
   decodable) and how updates report changed-row counts when key columns are
   also written.
4. Target version: additive 1.x minor (recommended) versus a later major.
