# shanhai/db/postgres

A PostgreSQL client that speaks the frontend/backend protocol directly. No
`libpq`, no C binding: the wire protocol, MD5, and SCRAM-SHA-256 are implemented
in MoonBit, so nothing needs to be installed on the host beyond the server
itself.

With an open `@postgres.Conn`, choose `query_params` for positional text
values or `query_rows` for named, typed values. This example reads the same
`notes(id, body)` columns both ways and prints only present text values.

```mbt check
///|
fn note_body(row : @db.Row) -> String? {
  match row.get("body") {
    Some(@db.Text(body)) => Some(body)
    _ => None
  }
}

///|
pub async fn print_note(
  conn : @postgres.Conn,
  id : Int64,
) -> Unit raise @postgres.PgError {
  let sql = "SELECT id, body FROM notes WHERE id = $1"
  let params = [@postgres.Int(id)]
  for row in conn.query_params(sql, params) {
    if row[1] is Some(body) {
      println(body)
    }
  }
  for row in conn.query_rows(sql, params) {
    if note_body(row) is Some(body) {
      println(body)
    }
  }
}

///|
pub async fn update_note(
  conn : @postgres.Conn,
  id : Int64,
  body : String,
) -> Int32 raise @postgres.PgError {
  conn.execute_params("UPDATE notes SET body = $1 WHERE id = $2", [
    @postgres.Text(body),
    @postgres.Int(id),
  ])
}

///|
test "read text from a named PostgreSQL result row" {
  let row = @db.Row::new(["id", "body"], [@db.Integer(7L), @db.Text("note")])
  assert_eq(note_body(row), Some("note"))
  let null_body = @db.Row::new(["body"], [@db.Null])
  assert_eq(note_body(null_body), None)
}
```

## Parameters

`query_params` / `execute_params` use the extended-query protocol:
`Parse`/`Bind`/`Describe`/`Execute`/`Sync`. The statement text and the values
travel in separate messages, so a value is never interpolated into SQL. `Param`
covers `Null`, text, integers, floats, booleans, and bytes; placeholders are
`$1..$n` (at most 65,535 parameters). Extended queries decode each message
as it arrives, then return the completed array of rows.
A negative-zero `Float` is bound as `-0`, preserving its sign in PostgreSQL
floating-point columns.

`query_rows` additionally parses `RowDescription` into named, typed
`@db.Row`s. The common OIDs (bool, int2/4/8, float4/8, bytea, text/varchar)
become `@db.Value`; numeric, timestamps, uuid, and json stay exact text.
`query_rows` decodes `bytea` to `Blob` with PostgreSQL's
[hex or escape output](https://www.postgresql.org/docs/17/datatype-binary.html).
Malformed output falls back to `Text`; NULLs and non-`bytea` columns keep
their usual types. `query_params` still returns raw server text.

Use `query_typed` for a custom parameterized report when an application
type implements `@db.RowDecoder`, the same trait SQLite
`Statement::all_typed` uses. It returns results in query order and returns
an empty array when no rows match. The decoder decides whether to accept
SQL NULL or substitute a default; returning `None` rejects the row and
raises `PgError::Decode` rather than silently dropping it. Use `query_rows`
to read the original columns without an application decoder.

The simple `query`/`execute` remain for DDL and single statements. The splitter
keeps comments with their statements and ignores chunks containing only
whitespace or complete comments. It recognizes explicit PostgreSQL
`E'…'` and `e'…'` escape strings, including continuations after a newline.
Ordinary literals follow the default `standard_conforming_strings=on`
rules. Simple queries still reject multiple statements; use migrations
to run scripts.

Only one operation may use a connection at a time; borrow another connection
for concurrent queries. A server SQL error is drained through `ReadyForQuery`.
Cancellation, broken transport, or entering the unsupported COPY protocol
instead closes the connection. No query is retried automatically: a write may
already have reached the server.

`@db.Update` and `@db.Delete` support `returning("id")` or
`returning_columns(["id", "name"])` with bare names. Render with
`to_sql(style=@db.Dollar)`, then use
`conn.query_rows(sql.text, params_of(sql.params))` to collect the updated
or deleted rows. No match yields an empty array. Result order is unspecified.

## Transactions

```moonbit nocheck
conn.transaction(async fn(c) {
  let _ = c.execute_params("INSERT INTO notes (body) VALUES ($1)", [Text("x")])
  // any raised error rolls back and propagates
}) catch { _ => () }
```

Nested calls use savepoints. If the callback catches a server error but leaves
the transaction failed, the helper rolls back the block and raises `Invalid`.
To recover inside a larger transaction, catch the error *outside* the nested
`transaction` call. If rollback or its savepoint release fails or is
interrupted, the helper closes this connection instead of reusing it with
unresolved work. A cleanup error does not replace the original caller
error. Disconnecting lets PostgreSQL roll back any unfinished transaction,
including outer work. A loan returned to its pool mid-transaction is also
closed rather than reused.

## Migrations

Migration execution ignores one UTF-8 BOM at the start of the supplied
SQL. The checksum still covers the exact supplied text, including the BOM;
adding or removing it changes the identity of an applied step.

`migrate(conn, steps)` orders migrations by version and checks each SHA-256
checksum under a transaction-scoped advisory lock. Setup and each step have
their own transaction on an idle connection. The bigint key
`6001118308031088466` is shared by all Shanhai runners in the same database,
including those using custom ledger names. Only cooperating runners serialize.

Use READ COMMITTED: a separate read after acquiring the lock sees newly
committed versions. Inside an outer transaction, savepoints do not release
the lock or commit the steps independently. Higher isolation levels can keep
an older snapshot. Server timeouts can interrupt a lock wait. Leave transaction
control to the runner; `create_table=false` requires an existing ledger with
`version`, `name`, `checksum` and `applied_at` columns. If a statement or
the ledger write fails on the server, the runner rolls back the step and
preserves its `PgError::Server` SQLSTATE and message.

`migration_status(conn, steps, table~)` reads the existing ledger with
one SELECT and takes no migration advisory lock. The optional table name
defaults to `schema_migrations`. It never applies or backfills steps. A
missing table or checksum column is a server error. Malformed or duplicate
ledger rows raise `Decode`. The ordered `@db.MigrationStatus` results use
the supplied name when available and compare SQL checksums, not labels
or the current schema. See [migration states](../../docs/DATABASE.md#migrations).

## Pool

`Pool` counts connections while they are opening, on loan, or idle. It raises
`Exhausted` at the cap instead of blocking. Use `Pool::run` to return the loan
automatically. A manual release is accepted once by its own pool and only
an idle (`I`) connection can be reused. Closing a pool prevents pending opens
from handing out new connections; each outstanding slot is freed on return.

## TLS

`Conn::connect` and `Pool::new` take the same `ssl_mode` and `root_cert`
(PEM file path) options. The driver sends `SSLRequest` and upgrades through
the standard-library async TLS client. Modes: `Disable`, `Prefer` (plaintext fallback),
`Require` (encrypt, no verification), `VerifyFull` (system roots or a supplied
PEM, host-name checked).

## Timeouts and limits

- A positive `connect_timeout_ms` (default 30 s) covers socket setup, TLS and
  login together, including when a pool opens a new connection.
- Server-side `statement_timeout` is set in the startup packet (default 30 s).
- Backend messages are capped at 64 MiB; a larger declared frame is a protocol
  error instead of unbounded buffering.
- `DataRow` length fields other than -1 cannot be negative.

## Authentication

| Method | State |
|---|---|
| `AuthenticationOk` (trust/peer) | supported |
| Cleartext password | supported |
| MD5 | supported (legacy) |
| SCRAM-SHA-256 | supported, verified against a live PostgreSQL 16 |
| SCRAM-SHA-256-PLUS (channel binding) | opt-in with `VerifyFull` on standalone and pooled connections |

## Typed tables

`PgTable` is the typed layer over this driver. It carries the table name, the
key column, the selectable columns, and a decoder, and it owns the safe CRUD
shapes:

```moonbit nocheck
///|
let users = PgTable::new(
  name="users",
  id_column="id",
  columns=["id", "name", "version"],
  decode=decode_user,
)

///|
let user = users.find(conn, @db.Text(id)) // User?

///|
let changed = users.update_where(
  conn,
  [("name", @db.Text("ada")), ("version", @db.Integer(2L))],
  [
    @db.Predicate::Eq("id", @db.Text(id)),
    @db.Predicate::Eq("version", @db.Integer(1L)),
  ],
)
// 1 on the first write, 0 once someone else has moved the version on
```

If `find` matches more than one row, it raises `PgError::Invalid` before
decoding. Use `list_where` when more than one match is expected.

For typed search, reuse the same filters to count and page matching rows:

```moonbit nocheck
///|
let filters : Array[@db.Predicate] = [@db.Ge("version", @db.Integer(2L))]

///|
let page = users.list_where(conn, filters, limit=20, offset=0)

///|
let total = users.count_where(conn, filters)
```

`list_where` orders by primary key, while `count_where` counts every
match without page limits. If you only need to know whether a match exists,
call `users.exists_where(conn, filters)`. It bounds the result to one
constant column in at most one row, with no ordering or row decoder.
Each call is a separate query. Empty predicates mean no filter on reads.

For nested AND, OR and NOT, use one `@db.Filter` with `list_filter`,
`count_filter`, `exists_filter`, `update_filter` or `delete_filter`. For example,
`users.exists_filter(conn, active)` binds the same grouped expression as
`count_filter` but only asks for `SELECT 1 ... LIMIT 1`. Empty groups are
errors, even when nested under NOT.

`update_where` and `delete_where` write through a `@db.Predicate` and report
how many rows changed. The affected-row count is what an optimistic lock
asks. Both refuse an empty predicate list, because an unguarded write
rewrites the whole table.

Assignments in `insert`, `insert_many`, `insert_get`, `insert_get_atomic`,
`insert_validated`, `upsert`, `update`, `update_get`, `update_many`,
`update_where`, `update_where_validated` and `update_filter` must use the exact bare names
declared in `columns`, including any explicitly assigned key. Duplicate
targets are rejected even if their case differs. Each write target is
limited to 63 ASCII bytes: use the actual column name instead of relying
on PostgreSQL to truncate it. This check does not change read
projections, filters or the general SQL builders.
The key declared by `id_column` has the same 63-byte limit when
`insert` returns it or `update` and `delete` use it to select a row.
With `columns=[]`, reads select `*` but no assignments are allowed and
`insert_get` has no columns to return. Filtering on unprojected columns
remains valid.

`PgTable::insert_many(conn, rows)` takes a nonempty batch of `insert`-style
rows with the same declared columns in the same order. One extended query
binds at most 65,535 values. The batch returns an affected-row count, not
keys. A failed or skipped row rolls back the batch; within a transaction
the helper uses a savepoint, so the caller may handle a constraint error.

`PgTable::update_many(conn, rows)` snapshots a nonempty list of distinct
`(Int64, changes)` pairs before I/O. Use the same nonempty ordered list
of declared non-key columns each time. Key and SET names are limited to
63 bytes to avoid PostgreSQL identifier truncation. Each extended query
binds the key last, with at most 65,535 parameters. These are separate
updates in input order inside one transaction or savepoint. Every key must
affect exactly one row or the batch rolls back. Success returns the count.

`users.upsert(conn, values, action=@db.UpdateColumns(["name"]))` uses one
bound INSERT on PostgreSQL 9.5+. Supply the declared `id_column` explicitly
(no NULL or NaN); it needs a non-deferrable, single-column primary key or
unique index without a predicate. A conflict updates only the named columns,
which must be a nonempty subset of inserted non-key fields. Alternatively,
`action=@db.DoNothing` skips a conflicting row. The result is an affected
count, not an id. Other errors follow normal PostgreSQL transaction rules.

`insert_get` returns the row the server made, through `RETURNING`:

```moonbit nocheck
///|
let user = users.insert_get(conn, [("name", @db.Text("ada"))]) // User
```

A uuid key comes back as text and is usable as such; `PgTable::insert` still
decodes the key as an integer, so a table with a non-integer key wants
`insert_get`. Pass an empty assignment list (`table.insert(conn, [])`)
to use database defaults and return only the generated integer key.
`insert` reads its single returned key by position, so
PostgreSQL's folding of unquoted key names does not affect it.

`insert_get` and `insert_validated` raise `PgError::Decode` before invoking
the decoder if `RETURNING` produces zero or multiple rows. These methods
do not roll back writes on decoding errors. Outside a caller-owned
transaction, the write may already be committed when the error is raised.

`PgTable::insert_get_atomic(conn, values)` opts into decoding exactly
one returned row before committing. A missing result, multiple rows, or
decoder rejection rolls back transactional effects. A nested call uses a
savepoint; the caller still owns the final commit and any deferred
constraint checks. Sequence increments and external side effects are not
undone. Use a decoder that only decodes.

`PgTable::update_get(conn, id, values)` binds the declared unique key
and returns the updated row through the table's decoder. A NULL or NaN
key is invalid. The key column for `update_get` and `delete_get` can be
at most 63 ASCII bytes. Use the actual key name rather than a longer
name PostgreSQL would truncate. `None` means no row was returned, which
can include a
suppressed update; trigger side effects may still occur. If more than one
row is returned or the decoder rejects it, the write rolls back. It uses
a savepoint in a caller-owned transaction. The decoder should only decode.
`PgTable::delete_get(conn, id)` uses the same rules to return the removed
row. It needs a nonempty descriptor projection; decoder rejection rolls
back database changes inside the transaction, including cascades.

`PgTable::insert_validated(conn, values, validate~)` checks the same insert
shape before calling `validate` with an `@db.Row` snapshot of the supplied
fields. Return an array of `@validation.Violation` from the pure validation
rules. A nonempty array yields `Err(violations)` without a database call.
An empty array executes the checked statement and yields `Ok(decoded_row)`
as for `insert_get`. Driver and decoding errors still raise `PgError`.

`PgTable::update_where_validated(conn, changes, predicates, validate~)`
checks just the supplied SET fields. It requires the same guard as
`update_where`. A rejection returns `Err(violations)` without a query.
Acceptance executes the original bound statement, returning `Ok(count)`
with an Int32 count, including zero if no rows matched.

Default and typed-table queries request text result formats. Numeric, UUID,
timestamp and JSON values can be decoded from text by the caller. A table
descriptor uses bare key and column names. Filters may reference qualified
columns, and the table itself can be schema-qualified (`public.users`).

Binary result decoding is available through `Conn::query_rows_binary` and
`PreparedQuery::query_rows_binary` for booleans, byte arrays, signed SQL
integers, single- and double-precision floats, UUIDs, and `oid`. UUIDs and
object identifiers match the text path (lowercase UUIDs and unsigned decimal
`oid`, respectively). The named `reg*` types are not included. Unsupported binary
column types return a decode error. `Conn::prepared_cache` is explicit and belongs
to one connection, not the pool. For standalone and pooled connections,
`require_channel_binding=true` with `VerifyFull` requires SCRAM-SHA-256-PLUS
instead of falling back. See the [database guide](../../docs/DATABASE.md)
for both opt-ins.

## Not implemented

- Binary decoding for types outside the supported set.
- `LISTEN`/`NOTIFY`, `COPY`, and streaming replication.
- Automatic per-pool prepared statement caching.

## Schema codegen and migration preview

`render_table_source(conn, name, table~)` introspects one ordinary base table
in the current schema and returns the shared `@db/schema_codegen` model,
decoder and typed table factory. Supported types: `integer`/`bigint`/`smallint`
-> `Int64`, `real`/`double precision` -> `Double`, `text`/`char`/`varchar` ->
`String`, `bytea` -> `Bytes`. Composite keys, generated columns, non-base
tables, and unsupported types (for example `numeric`, `boolean`, `uuid`, or
temporal types) raise `IntrospectionError` explicitly.

Read-only ledger inspection is available through
`@postgres.migration_status(conn, steps, table~)` and
`@postgres.migration_forward_preview(conn, steps, table~)`; both perform one
ordered SELECT with the shared checksum/prefix rules and never create a ledger
or take a migration lock. `@postgres.migrate` remains the execution runner.

## Verified

Without configuration the local server at `127.0.0.1:5432` is optional.
Setting any nonempty `SHANHAI_PG_HOST`, `_PORT`, `_USER`, `_PASSWORD` or
`_DATABASE` (same prefix) requires the live suite to connect. Use a dedicated
test database that permits temporary tables and plaintext development
connections, since one test explicitly disables TLS. Other tests compare
the negotiated mode with `pg_stat_ssl` and check that mandatory TLS either
encrypts or reports a refusal. Authentication coverage depends on the server
configuration.
