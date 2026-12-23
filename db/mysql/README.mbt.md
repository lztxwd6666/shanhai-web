# shanhai/db/mysql

A synchronous MySQL / MariaDB client with a typed table layer.

`libmariadb` is resolved with `dlopen` at first use: no headers at build time and
no `-lmariadb` at link time.

```moonbit nocheck
let conn = @mysql.Conn::open(user="app", password="...", database="app")
let _ = conn.execute("INSERT INTO notes (body) VALUES (?)", ["hi 'there'"])
let rows = conn.query("SELECT body FROM notes WHERE body = ?", ["hi 'there'"])
conn.close()
```

## Why the text protocol

The prepared-statement protocol needs a byte-exact `MYSQL_BIND` struct whose
layout differs between client library versions; guessing it corrupts the stack.
The driver therefore uses `mysql_real_query` for statement execution and never
sends a guessed bind layout. There are two parameter paths:

- The legacy string helpers (`interpolate`, `query`, `execute`) escape quoted
  strings with `mysql_real_escape_string`. They remain client-side quoting, not
  server-side binding. A `?` inside SQL quotes or comments is still replaced;
  put a literal question mark in a parameter rather than in the template.
- Typed helpers (`interpolate_values`, `execute_values`,
  `execute_values_with_insert_id`, `query_bytes_values`, `query_rows_typed`)
  accept `@db.Value`: SQL `Null` becomes `NULL`, `Integer` a decimal literal,
  `Real` a finite decimal (non-finite values raise `Encode`), `Text` an escaped
  quoted literal, and `Blob` a hex literal `X'...'` preserving every byte,
  empty blobs and non-UTF-8 sequences. The placeholder count must match.
  Text values use `quote`; never use it for identifiers. This is a parameter-safe
  typed binding path on the text protocol, not server-side prepared binding.

## Typed tables

`@mysql.Table[T]` mirrors the SQLite `@db.Table` and PostgreSQL
`@postgres.PgTable` shapes. Build one with `Table::new` (optionally supplying
`types~ : Map[String, ColumnType]`) or share a declaration with
`@db.TableSchema::new` and `Table::from_schema`. Supported operations:

`find`, `list`, `list_where`, `list_filter`, `count`, `count_where`,
`count_filter`, `insert`, `insert_get`, `insert_validated`, `insert_many`,
`insert_many_strict`, `update`, `update_where`, `update_filter`, `update_many`,
`upsert`, `delete`, `delete_where`, `delete_filter`, and `exists_where`. Identifiers are validated before SQL is built; undeclared
write columns, empty update/delete predicates, unmatched cursor bounds and
duplicate keyed batches fail explicitly. `insert_get` uses `RETURNING`
(MariaDB 10.5+; Oracle MySQL 8 rejects the syntax). `insert` returns the
connector insert ID (or zero); `update` and `update_where` return MySQL's
changed-row count, so assigning identical values reports zero. `update_many`
therefore requires each key to change a row; missing keys or zero-change rows
fail and roll back the batch. `upsert` uses `ON DUPLICATE KEY UPDATE`;
`DoNothing` performs a no-op update. `insert_many` and `insert_many_strict`
run one transaction and require the exact affected-row count; MySQL has no
per-statement `OR ABORT` modifier, so atomicity relies on the transaction and
the server's strict SQL mode. Batch helpers open their own transaction and
therefore cannot be called inside an existing `Conn::transaction` callback.

`list_filter`, `count_filter`, `update_filter`, and `delete_filter` accept
the shared `@db.Filter` grouped expression (`all`/`any`/`negate` over
predicates, including `IsNull`, `IsNotNull`, and `In`). Empty or over-complex
groups and unvalidated identifiers fail before SQL; `update_filter` returns
MySQL's changed-row count. Differences from the other typed tables are listed
in the [database capability matrix](../../docs/DATABASE.md#typed-table-capability-matrix):
`update_get`, `delete_get`, and `insert_get_atomic` are unsupported in 1.x
(MariaDB 10.11 has no `UPDATE ... RETURNING`, and Oracle MySQL 8 has no
`RETURNING`). `insert_get` does not itself roll back on decoder rejection.
In autocommit the insert may already be committed. In a caller-managed
transaction, a propagated decoder error follows the usual rollback rules.

## Results and binary decoding

`query` returns positional text rows (`Array[Array[String?]]`); invalid UTF-8
raises `MysqlError::Decode(column~)`. `query_bytes` and `query_bytes_values`
return owned raw bytes without UTF-8 decoding: SQL `NULL` is `None`, empty bytes
are `Some(b"")`, and arbitrary bytes are preserved. `query_map` maps positional
text rows after draining all results.

`query_rows_typed(sql, params, columns, types)` returns named `@db.Row` values
using explicit names and declared `ColumnType`s: `Text` requires strict UTF-8,
`Int` parses decimal integers, `Real` parses floats, and `Bytes` keeps raw
bytes as `@db.Blob`. SQL `NULL` always becomes `@db.Null`; empty text and empty
blob remain distinct. `decode_cell` applies the same rules cell by cell; a
malformed value raises `Decode(column~)`. A table without a declared type uses
generic decoding: valid UTF-8 becomes `Text` and other bytes become `Blob`.
`Table::from_schema` uses this generic decoding because `TableSchema` carries
only column names; use `Table::new(types~=...)` for exact binary/text decoding.

`execute_with_insert_id` returns the first affected-row count and optional
connector insert ID from one execution (`(0L, None)` for a row set). Later
results are drained; errors in later results still raise. NULL is distinguished
from an empty string by the adapter checking the row pointer rather than
`mysql_fetch_lengths` alone.

## Transactions and pools

`Conn::transaction` commits when its callback returns and rolls back when it
raises, preserving the original error. It rejects nested helper calls; manual
transaction-control SQL and statements that implicitly commit are outside its
contract. A rollback/commit failure closes the connection.
`Conn::transaction_result` commits `Ok` and rolls back `Err` for typed outcomes,
preserving the original `Err`. `Pool` is a synchronous bounded connection pool
with acquire/release, `run`, `transaction`, `transaction_result`, reset-session
reuse and retirement of non-restorable sessions. Use transactional tables and
never retain a borrowed connection past its callback.

## Schema codegen and migration preview

`render_table_source(conn, name, table~)` reads `information_schema` for one
ordinary base table in the current database and returns the shared
`@db/schema_codegen` MoonBit model/decoder/table factory. Supported types:
integer family -> `Int64`, `FLOAT`/`DOUBLE`/`REAL` -> `Double`, string families
-> `String`, blob/binary families -> `Bytes`. Composite keys, generated
columns, non-base tables, and unsupported types such as `DECIMAL`, `JSON` or
temporal columns raise `IntrospectionError` explicitly. Nullability and the
single nonnullable primary key follow the shared codegen scope; defaults and
indexes are not inferred.

`migration_status(conn, steps, table~="schema_migrations")` and
`migration_forward_preview(conn, steps, table~)` perform one ordered read of an
existing ledger without creating or modifying it, using the shared ordering,
checksum and verified-prefix rules from `@db`. The table name must be a plain
identifier. MySQL has no migration execution runner (unsupported in 1.x; MySQL DDL
implicitly commits); the shared preview is read-only and rollback/in-place
apply boundaries match the [database guide](../../docs/DATABASE.md#migrations).

## Timeouts

`Conn::open` sets `MYSQL_OPT_CONNECT_TIMEOUT`, `MYSQL_OPT_READ_TIMEOUT`, and
`MYSQL_OPT_WRITE_TIMEOUT`, defaulting to 5 s. Public options use positive
milliseconds; Connector/C uses whole seconds, rounded up. These are connector
network timeouts, not a hard end-to-end statement deadline.

## Runtime model

This driver is **synchronous**: every call blocks the calling thread in
`libmariadb`. Use it with an explicit pool or bounded worker, or prefer
`db/postgres` for async networked deployments.

## Live tests

The default local server at `127.0.0.1:3306` is optional. Setting any nonempty
`SHANHAI_MYSQL_HOST`, `_PORT`, `_USER`, `_PASSWORD` or `_DATABASE` (same prefix)
requires the integration suite to connect. Use a dedicated disposable test
database where the account can create tables and temporary tables.

## Limitations

- Client-side typed encoding is not server-side prepared binding; kept values
  never become SQL syntax but templates remain trusted application SQL.
- `insert_get` requires MariaDB `RETURNING`; Oracle MySQL 8 is not supported for
  that method. `update_get`, `delete_get`, and `insert_get_atomic` are
  unsupported in 1.x; use explicit transactions with select/update or
  `insert_get` when the shapes fit.
- MySQL `update`/`update_where`/`update_many` count changed rows; identical
  assignments report zero.
- `NO_BACKSLASH_ESCAPES` is unsupported. Depending on the client library,
  `mysql_real_escape_string` may reject the operation in this mode.
- `migration_status`/`migration_forward_preview` are read-only; the MySQL
  migration execution runner is unsupported in 1.x (MySQL DDL implicitly
  commits).
