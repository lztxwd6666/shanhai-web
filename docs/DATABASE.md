# Database layer

Status: **SQLite, PostgreSQL, and MySQL/MariaDB have typed table CRUD, bounded
pools, explicit transactions, and shared schema declarations.** MySQL uses
client-side typed parameter encoding and result decoding over its text
protocol; SQLite and PostgreSQL use native prepared/extended protocols. The
design goal is production correctness — parameterized SQL, bounded pools,
explicit transactions, and errors that say what happened — not a query DSL.

## Packages

| Package | Transport | Runtime |
|---|---|---|
| `db` | SQLite via `dlopen`'d `libsqlite3` | synchronous |
| `db/postgres` | PostgreSQL protocol v3 in MoonBit | asynchronous |
| `db/mysql` | MySQL text protocol via `dlopen`'d `libmariadb` | synchronous |
| `db` (migrations: `migrate.mbt`, `@db.run`/`@db.Migration`) | versioned SQL steps over `db.Conn` | synchronous |
| `db/postgres` (migrations) | `@postgres.migrate`, status, and pending-prefix preview | asynchronous |
| `db/mysql` (migration preview) | read-only status and pending-prefix preview over `@mysql.Conn` | synchronous |

A pool limits loans, not the time SQLite spends waiting on a lock on the
calling thread. The [isolated reservation example](../examples/sqlite_isolated_write/README.md)
runs a fixed write transaction in an app-owned child and admits one write at
a time. A bounded read-only startup child checks the initialized WAL file,
stock row and receipt projection before binding, refusing an absent or
incomplete startup database. Keep the initialized path stable. A separate
single read-only child slot can look up committed receipts
while a write is waiting; neither slot queues requests. Cancellation reaps
the child before releasing its slot; it does not imply an unacknowledged
write rolled back. The example's keyed
route commits a business ID alongside the stock change: callers can read
the durable receipt after a restart without repeating the write. The
SQLite and MySQL drivers themselves remain synchronous.

## Share a typed table declaration

Declare the name, key, projected columns, and row decoder once with
`@db.TableSchema::new`. Pass it to `@db.Table::from_schema` for SQLite,
`@postgres.PgTable::from_schema` for PostgreSQL, or `@mysql.Table::from_schema`
for MySQL. Each handle owns its own projection and keeps its driver's write
rules. All projected columns are writable by default. Use
`schema.with_writable_columns(["body"])` to read additional columns such as a
trigger-maintained score while rejecting explicit typed writes to them.
The list must be a unique subset of the projection, and may be empty.
This is a declaration, not database introspection; it does not modify raw
builders. SQLite typed CRUD quotes each validated identifier segment, so a key
named `current_date` compares the stored column, not SQLite's clock.
Typed rows preserve the previous identifier spelling when SQLite reports
the generated expression text, while ordinary metadata retains actual
schema names and qualified labels. Raw SQL, portable builder output and
the other backend adapters are unchanged.
This shares the declaration, not connections, transactions, or SQL dialects. MySQL can also declare optional per-column `ColumnType`s with
`@mysql.Table::new(types~=...)` for exact `Text`/`Int`/`Real`/`Bytes` result
decoding.

### Typed table capability matrix

The common CRUD surface is `find`, `list`, `list_where`, `list_filter`,
`count`, `count_where`, `count_filter`, `insert`, `insert_get`,
`insert_validated`, `insert_many`, `insert_many_strict`, `update`,
`update_where`, `update_filter`, `update_many`, `upsert`, `delete`,
`delete_where`, `delete_filter`, and `exists_where`, with grouped
`@db.Filter` expressions, `NULL` vs empty values, raw bytes, Unicode, declared
write-column checks, empty-predicate/empty-group guards on updates/deletes,
and nonunique `find` rejection tested across the three backends.
Backend-specific differences are explicit:

| Surface | SQLite `@db.Table` | PostgreSQL `PgTable` | MySQL `Table` |
|---|---|---|---|
| Runtime / error | sync, `DbError` | async, `PgError` | sync, `MysqlError` |
| Parameter binding | SQLite prepared bind | extended protocol `$n` | typed client encoding (`interpolate_values`: escaped text, decimal numbers, `X'hex'` blobs, `NULL`) |
| Result decoding | native prepared `Value` tags | text by default; opt-in `query_rows_binary` | Text-protocol result decoding via `query_rows_typed` with explicit `ColumnType`: strict UTF-8 `Text`, decimal `Int`/`Real`, raw `Bytes`/`Blob`; `query_bytes_values` preserves NULL vs `b""` vs arbitrary bytes |
| Native server-side prepared execution | yes | yes | not implemented by Shanhai; standalone Connector/C support does not establish driver support |
| `insert` return | rowid / integer key | returned integer key | connector insert ID (0 when none) |
| `insert_get` | `RETURNING` (SQLite 3.35+) | `RETURNING` | `RETURNING` requires MariaDB 10.5+; Oracle MySQL 8 rejects it |
| `insert_many` / strict | batch + `OR ABORT` strict | atomic batch | one transaction + exact affected count; both strict/alias rely on strict mode and rollback (no `OR ABORT`) |
| `update` / `update_where` count | SQLite change count (ordinary identical assignment on matching row also counts) | matched/returned count rules | MySQL changed rows (identical value reports 0) |
| `update_many` | keyed batch, savepoint-safe | keyed batch | rejects zero-change rows; opens its own transaction (cannot nest) |
| `upsert` | `ON CONFLICT` | `ON CONFLICT` | `ON DUPLICATE KEY UPDATE`; affected count follows MySQL semantics |
| `update_get` / `delete_get` / `insert_get_atomic` | yes | yes | unsupported in 1.x (MariaDB 10.11 has no `UPDATE ... RETURNING`, Oracle MySQL 8 has no `RETURNING`; `insert_get` does not itself roll back on decoder rejection: in autocommit the insert may already be committed, and an explicit caller transaction follows its normal rollback rules) |
| `list_filter` / `count_filter` / `update_filter` / `delete_filter` | yes | yes | yes — shared `@db.Filter` builder; `update_filter` returns MySQL changed-row count; empty groups rejected |
| Nested transaction callbacks | savepoints | savepoints | rejected with `nested_transaction` |
| Schema codegen | `sqlite_codegen.render_table_source` | `postgres.render_table_source` | `mysql.render_table_source` |
| Migration preview | SQLite snapshot CLI + `migration_forward_preview` | `migrate` + `migration_status` / `migration_forward_preview` | read-only `migration_status` / `migration_forward_preview`; execution runner unsupported in 1.x (MySQL DDL implicitly commits) |

The three backends share the `@db/schema_codegen` renderer. PostgreSQL
and MySQL table introspection requires a live connection and rejects
unsupported types, generated columns, composite keys, and non-base tables
rather than approximating them. The SQLite CLI uses a local snapshot and
also supports [STRICT tables with read-only generated non-key columns and
a bounded two-integer composite key](#generate-a-typed-model-from-sqlite),
plus [read-only models for supported views](../db/sqlite_codegen/README.mbt.md#read-models-for-views).

## PostgreSQL SCRAM channel binding

For a standalone connection, pass `require_channel_binding=true` alongside
`ssl_mode=VerifyFull` to require SCRAM-SHA-256-PLUS over verified TLS. If the
peer binding is unavailable or the server does not offer PLUS authentication,
the connection fails rather than falling back. VerifyFull continues to check
the server certificate and hostname. This opt-in was verified against
PostgreSQL 17.12. Pass the same option to `@postgres.Pool::new` to enforce
it for each pooled connection. Errors opening a connection are reported
when a pool acquisition attempts to connect.

## PostgreSQL prepared query caching

Use `@postgres.Conn::prepared_cache(capacity)` on a standalone connection to
opt in to an exact-SQL cache for `query_rows` and `query_typed`. It prepares
on a miss, evicts the oldest insertion at capacity, and returns a missing-statement error
without replay. Serialize operations on the cache and its owning connection,
and close the cache when done. This does not change default queries or pools.

With an application type `Reading` that implements `@db.RowDecoder`, use:

```moonbit
let rows : Array[Reading] = cache.query_typed(
  "SELECT reading FROM samples WHERE device_id = $1",
  [@postgres.Int(7L)],
)
```

A decoder error returns no partial list and leaves the statement cached.

## Borrow a connection for one transaction

SQLite, PostgreSQL, and MySQL pools offer `Pool::transaction`. The callback
receives one connection; commit or rollback runs before returning the loan.
Do not retain the connection past the callback. PostgreSQL callbacks are async;
SQLite and MySQL callbacks are synchronous. Backend transaction and SQL
constraints still apply. This is explicit, not per-request middleware.

On PostgreSQL, use `conn.read_snapshot(async fn(tx) { ... })` for a read-only
Repeatable Read snapshot shared by several report queries. It requires an
idle connection and cannot replace the isolation of an active transaction.
With a PostgreSQL pool, use `pool.read_snapshot` to hold one loan for the
entire report and release it after the transaction finishes.

For a typed business outcome on SQLite, return `@db.Commit(Ok(value))`
or `@db.Rollback(Err(reason))` from `@db.Pool::transaction_decide`. The
decision is acknowledged before the value returns. The generated SQLite
model fixture tests a committed insert and a declined update plus insert
against an independent SQLite reader. On an existing SQLite loan, use
`Conn::transaction_decide` to accept or decline optional work without
throwing. Inside a transaction it uses a savepoint: rollback discards
that scope, while commit releases it but leaves the outer transaction in
charge. The [inventory example](../examples/sqlite_unit_of_work/README.md)
keeps a reservation and discards an optional bonus independently.
To validate a final value that an
SQLite `AFTER INSERT` trigger writes, re-read the typed row on the same
loan before returning the decision. The
[scored note fixture](../examples/sqlite_model/scored_note_test.mbt.in) contrasts the
initial score from `insert_get` with the stored score from `find`, then
commits or rolls back based on the stored value. Its independent reader
confirms only the accepted row persists. The generated model fixture also
confirms that omitting a nullable BLOB with an empty default differs from
explicitly binding NULL: the default
and a bound empty BLOB decode as empty bytes, while NULL decodes as None.
PostgreSQL and MySQL also expose
`Pool::transaction_result` for business decisions, but choose their own
error and connection handling; the SQLite fixture does not verify those
drivers or MySQL parameter binding. The unified three-backend request handler
behavior matrix, including deferred-response rejection, callback errors, loan
return, and cleanup-failure tests, lives in
[integrations/README.mbt.md](../integrations/README.mbt.md#request-transaction-handler-behavior-matrix).

## MySQL transaction callbacks

`@mysql.Conn::transaction` commits when the callback returns or attempts to
roll back when it raises, preserving the original error. Use transactional
tables and an idle session without a manually started transaction. Nested
helper calls, manual transaction-control statements and SQL that implicitly
commits are outside the helper's contract. A connection is closed if rollback
fails, and a transport error during commit does not establish the outcome.

For an HTTP handler using explicit decisions, run the
[MySQL transaction example](../examples/mysql_transaction/README.md).
Two HTTP 200 responses represent opposite transaction decisions; an
independent SQL query checks that only the committed row persists.

## Design principles

**Keep values separate from statement structure.** SQLite binds values into
prepared statements; PostgreSQL uses the extended query protocol
(`Parse`/`Bind`/`Execute`/`Sync`). MySQL/MariaDB keeps its legacy text
protocol: raw string helpers quote values client-side, while typed helpers
(`interpolate_values`, `execute_values`, `query_bytes_values`) encode
`@db.Value` explicitly (escaped text, decimals, finite reals, `X'hex'` blobs,
`NULL`). This is a parameter-safe typed binding path, not server-side prepared
binding; templates remain trusted application SQL. The query builders put
placeholders in value positions. The only caller text they put into SQL is an identifier,
validated as
`[A-Za-z_][A-Za-z0-9_]*` per segment. Table names and read references may
be qualified. INSERT and UPDATE targets must be bare and distinct, ignoring
ASCII case for duplicate detection.

Use SQLite `Conn::prepare_one` to check trusted SQL intended as a single
statement. SQLite compiles the first statement, then the helper checks
the remaining text without preparing it. Rejected input can still have
first-statement preparation effects (for example, certain PRAGMAs).
This is not a security boundary. Legacy `prepare` still compiles the
first statement only; use `exec` for scripts.

**Reads and writes share predicates.** `Select::where_pred` and
`Select::where_all` accept the same `Predicate` vocabulary as write builders.
When a builder captures an `In` predicate, it copies the values. Reusing
the array for a later query does not change a previously built statement.
SQLite, PostgreSQL, and MySQL typed tables expose `list_where`,
`count_where`, and `exists_where`; `Table::from_schema` shares the declaration
across all three. Use `count_where` for a total. For a yes/no answer use
`exists_where`, which binds the same predicates and asks for at most one
constant result (`SELECT 1 ... LIMIT 1`) without ordering or decoding.
An empty predicate list tests whether the table is nonempty. Separate read
calls are not one snapshot by default.

**Typed optional queries.** Use SQLite `Statement::optional_typed(values)`
or PostgreSQL `Conn::query_optional_typed(sql, params)` for a custom
query that should return zero or one row. For example, a lookup by an
imported reference can report duplicates instead of picking the first
match. A second row raises a decode error before the row decoder runs.
SQLite resets the statement, including on failure. Use its existing
`one_typed` if you deliberately want only the first match. Neither
optional method rolls back an executed write on a decode error.

**Typed key lookups.** `find(conn, key)` on SQLite or PostgreSQL returns
`None` when no row matches the declared key. It decodes exactly one
matching row. If two or more rows match (for example, in a view without a
unique key), it raises the driver's `Invalid` error before decoding.
Use `list_where` when duplicates are expected.

**Grouped conditions.** `Select`, `Update` and `Delete` accept a `Filter`
via `where_filter`. Wrap a `Predicate` with `Filter::pred`, combine filters with
`Filter::all` (AND) or `Filter::any` (OR), and call `negate` for NOT.
An empty group is invalid. The renderer bounds groups at 32 levels and 1,024
expanded children per statement, preserving parameter order through every
branch. `to_count_sql` uses the same groups as the page query.
`Table` and `PgTable` take a `Filter` directly in `list_filter`, `count_filter`,
`exists_filter`, `update_filter` and `delete_filter`. For a yes/no check,
`exists_filter` uses the same bounded query as `exists_where` but preserves
grouping and rejects empty groups. Existing `*_where` methods still take
flat predicate lists.

**Distinct rows.** `Select::distinct()` removes duplicate projected rows
before pagination. Its `to_count_sql` counts the unpaged distinct result,
including NULLs, with the same filters and bindings. Ordinary selects still
count all matching records without rendering the projection.

**Column joins.** `Select::inner_join` and `Select::left_join` match
`existing.column = new.column` with validated table names, not raw ON
expressions. A table can be schema-qualified. Its last segment is its visible
name unless `inner_join_as` or `left_join_as` supplies an alias. For example,
`.left_join_as("staff", "boss", "staff.boss_id", "boss.id")` joins the same
table twice. Use the alias to refer to that role, including in later joins.
Choose a bare nonreserved name of at most 63 ASCII bytes. Visible names
must be unique ignoring ASCII case; aliased queries also reject collisions
in the first 63 bytes. Counts keep the same joins and filters, including
one-to-many multiplicity unless the result is grouped or distinct.

Use `left_join_as_filter` to put a bound `Filter` on the right side of an
aliased LEFT JOIN. Qualify its columns with visible aliases. Unlike a
WHERE condition, the ON filter preserves projects with no qualifying
right-hand rows. Its parameters bind before WHERE values. The
[open-notes report](../examples/sqlite_open_notes/README.md) verifies
grouped counts, including zero, using a disposable SQLite database.

Use `count_matching` to filter one aggregate without changing the report's
input. Its conditional count ignores NULL predicates and returns zero on empty
scalar input; projection values bind before source values. The
[SQLite job-count report](../examples/sqlite_job_counts/README.md) checks a
populated and empty team against three independent counts.

Use `Select::union_all_sql` for two selections with the same ordered
`columns_as` labels and compatible SQL types. It preserves duplicates,
binds each branch's values left to right, and leaves branch ordering and
limits local. Pass `order` with exact output labels for outer ordering;
without it the combined row order is unspecified. See the
[SQLite receipt history](../examples/sqlite_receipt_history/README.md)
for a bounded active branch and archive read.

Use `Select::from_as("staff", "employee")` to name the source table
in a query. After aliasing it, use `employee.column` rather than the
physical table name in qualified columns and join conditions. Matching
count queries use the same alias and bindings.

**Output labels.** On SQLite and PostgreSQL, `Select::columns_as`
replaces the whole projection with a nonempty list of `(source, label)`
pairs. Use it to distinguish `staff.id` from `boss.id`. Sources may be
qualified; labels are bare ASCII names unique ignoring ASCII case and,
on PostgreSQL, at most 63 bytes. Quoted output labels preserve spelling
for row lookups. `columns` replaces an aliased projection; `group_by`
cannot be combined with it. Plain counts validate but omit the projection.
Distinct counts include it in the unpaged subquery. To sort by an exact
declared label, call `order_by_output(label, direction)`. The builder
quotes the label, including keywords and mixed-case names. Multiple
output sorts follow call order; combining them with `order_by` is an
error. Counts validate but omit the sorting and pagination. Legacy
source-based `order_by` is unchanged.

For an explicitly ordered source column, call
`order_by_nulls("shipped_at", Asc, nulls_first=false)` to sort NULLs
last. To order by a projected label instead, use
`order_by_output_nulls("Gross", Desc, nulls_first=false)`: groups with no
amount sort after groups with totals. Combine it with `order_by_output`
for tie-breakers, not with source-based sorts. Explicit NULL placement
requires SQLite 3.30+ or PostgreSQL; it is not MySQL syntax. Sort keys
without an explicit placement keep each engine's default.

**Grouped aggregates.** `Select::group_by` takes nonempty keys and named
aggregates (`CountAll`, `Count`, `Sum`, `Avg`, `Min`, `Max`). Project only
grouping keys alongside the aggregates. This avoids SQLite's arbitrary
ungrouped values on queries PostgreSQL would reject. `to_count_sql` counts
the groups after filtering but before ordering or pagination. PostgreSQL
rendering (Dollar) limits grouping key names and aggregate aliases to
63 ASCII bytes. Only the final segment of a qualified key is checked
for this limit. This prevents truncated result labels; SQLite's behavior
is unchanged. Grouping and `distinct()` are mutually exclusive.

For a report over all matching rows, `Select::aggregate` projects named
aggregates without grouping keys. `count_distinct("customer_id", label="buyers")`
adds a count of distinct non-NULL values to a grouped or table-wide report;
it does not change the report's grouping keys.

Use `order_by_output` with the exact spelling of a projected aggregate
alias or the final segment of a projected grouping key. For example,
sort by `"Team"` if the projected key was declared as `"sales.Team"`,
even though PostgreSQL returns the name `team`. Grouped sorts use the
column's position in the SELECT list, so result column names and count
SQL are unchanged. Use `order_by` for an unprojected grouping key; don't
mix the two ordering methods.

For a grouped query declaring `("rows_n", CountAll)`, use
`.having("rows_n", AtLeast, Integer(2L))` to keep groups with two or more
rows. Name a declared aggregate exactly. The builder compares the aggregate
itself, binds thresholds after WHERE values and joins comparisons with AND.
The unpaged total counts only groups that pass HAVING.
Use `having_null("gross")` to look for groups whose sum is NULL or
`having_not_null("gross")` to keep known totals, including zero. These
checks add no placeholder. Both the page and the total keep the same
groups; `where_null` instead filters the input rows before aggregation.
HAVING on a scalar `aggregate` or table-wide `count_distinct` report is
accepted only with `Dollar` (PostgreSQL) placeholder style. With `Question`
style it requires an explicit `group_by`; otherwise `having`,
`having_null`, and `having_not_null` raise `DbError::Invalid`, because
SQLite does not accept HAVING without GROUP BY.

**The typed tables guard their writes.** `Table` and `PgTable` only accept
assignments whose spelling exactly matches a name declared in `columns` at
construction, including an explicitly assigned key. Add any previously
unlisted write targets to that list; the decoder can ignore the extra
columns. An empty list still selects `*` for reads, not a wildcard for writes.
Filters can reference columns outside the projection. PostgreSQL typed
writes reject assignment targets longer than 63 ASCII bytes before I/O,
rather than silently truncating them to another column. Use the actual
name in the declaration and assignment. The same limit applies to the
declared PostgreSQL key name when `insert` returns it or `update` and
`delete` use it to select a row. SQLite, explicitly supplied filter
identifiers, read projections and general builders are unchanged.

`Table::update_where` and
`Table::delete_where` refuse an empty predicate list, and they report the
number of affected rows. The bare builders stay unguarded on purpose: `Update::to_sql` and
`Delete::to_sql` with no condition render a whole-table write, and that is a
dangerous way to use them. A maintenance job that intentionally updates
or deletes every row can use a lower-level builder or prepared statement.
The typed methods require a condition, but cannot tell whether that condition
matches every row.
`PgTable::update_where` and `PgTable::delete_where` behave the same way.

Do not treat an UPDATE count as a portable existence check. PostgreSQL counts
matching rows even if an assignment keeps the old value. MySQL's text driver
uses the default changed-row count, so the same assignment can return zero
for an existing row. SQLite reports its native change count. For optimistic
locking on an ordinary versioned table, include the expected version in the
predicate and advance the version in the same UPDATE. An idempotent assignment
alone cannot distinguish a stale version from an unchanged row across drivers.
The SQLite [file-backed example](../examples/sqlite_model/verify.py) compiles
a generated versioned model and opens two connections to the same database.
Both read the same version before either writes. The first guarded update
changes one row; the second, using its stale read, changes none. An
independent SQLite reader confirms only the first update persisted.

**Explicit relation loading.** The generated-model example also derives
the source table names and primary-key columns from its exported Project and
ProjectNote schemas and loads a small requested parent-key set using one
bound LEFT JOIN. It projects distinct aliases, calls `Statement::all_typed`
once and delegates decoded parent and child rows to the generated codecs.
A nullable child is represented by an empty notes array rather than a
constructed placeholder record; parent and child order are explicit. See
[`load_projects_with_notes`](../examples/sqlite_model/project_note_test.mbt.in)
in the disposable fixture. An independent SQLite query confirms two ordered
notes, a parent without notes, and exclusion of an unrequested parent.
This is an application-level relation pattern, not implicit relationship
metadata, an identity map, or a cross-backend live claim. Keep the selected
parent set and returned rows bounded, since all_typed collects the result.

**Batch inserts.** `Table::insert_many` and `PgTable::insert_many` bind one
multi-row INSERT inside a transaction or savepoint and require every row
to be inserted. Each row must supply the same nonempty, ordered declaration
of write targets. Empty batches are invalid. The per-batch limits are 999
values for SQLite and 65,535 for PostgreSQL. There is no implicit chunking.
SQLite's default honors schema conflict policies: ROLLBACK can abort the
outer transaction and REPLACE can remove a conflicting row. The opt-in
`Table::insert_many_strict` uses `INSERT OR ABORT` instead. A constraint
failure rolls back the batch without replacing existing rows or ending the
outer transaction. Triggers can still alter rows or explicitly roll back
the entire transaction. PostgreSQL batch behavior is unchanged.

**Per-key updates.** `Table::update_many` and `PgTable::update_many` accept
a nonempty list of `(Int64, changes)` pairs for a unique integer key. IDs
must be distinct. Every SET list uses the same nonempty, ordered, declared
columns and cannot assign the key, even with different casing. SQLite
also reserves `rowid`, `_rowid_` and `oid` as targets. PostgreSQL key and
SET names may not exceed 63 bytes. The key can be outside the projection.

`Update::batch_sql` validates and snapshots the entire input before I/O.
The typed methods run one bound UPDATE per key, in order, in one transaction
or savepoint. Each execution must affect exactly one row. A missing or
nonunique match or an error rolls back the batch. Success returns the
affected count. SQLite uses `UPDATE OR ABORT` to override schema conflict
policies, but triggers can still explicitly roll back the outer transaction
or cause other side effects. For identical changes across many keys, use
`update_where` with an `In` guard instead.

**Keyed upserts.** `Table::upsert` and `PgTable::upsert` use one bound
`Insert::upsert_sql` statement for a regular SQLite 3.24+ table (Question)
or PostgreSQL 9.5+ (Dollar), not MySQL. The supplied `id_column` must be
declared, non-NULL, not NaN and backed by a non-partial, single-column unique
index or primary key (non-deferrable on PostgreSQL). Choose `DoNothing` or
`UpdateColumns` with a nonempty list of inserted non-key fields. Affected
counts distinguish a skipped row from an insert or update. SQLite's
`INSERT OR ABORT` prevents unrelated schema-level REPLACE or IGNORE policies
from silently changing the result.

**SQLite rowids.** `Table::insert` is for SQLite rowid tables. It returns
the rowid, which need not be the declared key. If a constraint or trigger
skips the insert, it raises `DbError::Step`. Use `insert_get` for typed
keys on either driver or for SQLite `WITHOUT ROWID` tables.

**All-default inserts.** Pass `[]` to `Table::insert` or `PgTable::insert`
to insert one row with `DEFAULT VALUES`. No descriptor projection or
decoder is needed. SQLite returns the rowid; PostgreSQL returns the
declared integer key. An explicit `Null` assignment remains SQL NULL.
Database constraints still apply.

**An insert can hand back the row it made.** `insert_get` on either typed
table returns the inserted row through `RETURNING`, so a server-generated key
and every DEFAULT column come back without a second query. On PostgreSQL
that is how a uuid key comes back: the result value is decoded as exact text,
and `PgTable::insert`, which decodes the key as an integer, is not the right
call for such a table.

Use `insert_get_atomic(conn, values)` on either driver to decode exactly
one returned row before commit. No returned row (including a suppressing
trigger), multiple rows, or decoder rejection rolls back transactional
effects. Inside a caller transaction the helper uses a savepoint; the
caller still owns the final commit and deferred checks. SQLite uses
`INSERT OR ABORT` for this opt-in only; a trigger can still explicitly
roll back the outer transaction, and SQLite RETURNING excludes later
AFTER-trigger changes. A rollback does not undo sequence increments or
external effects. Decoders should only decode. `insert_get` and
`insert_validated` keep their existing semantics.

**Opt-in insert validation.** On both typed tables, `insert_validated`
checks the assignment names and builds the bound `insert_get` statement
before running your `validate` callback. Check the supplied fields with
the [pure validation rules](../validation/README.mbt.md). A nonempty
list of violations yields `Err(violations)` without executing SQL. An empty
list accepts the snapshot and returns `Ok(decoded_row)`. Structural,
database and decoding errors remain driver errors, not violations.

SQLite `Table::update_filter_validated` combines SET-field validation with
a grouped `Filter`. The filter and assignment are rendered before calling
the validator, which sees only the SET fields; violations return without
running an update. The [review queue example](../examples/sqlite_review_queue/README.md)
checks team membership and grouped eligibility with an independent SQLite
readback.

**Opt-in update validation.** `update_where_validated` requires a nonempty
predicate list and validates the statement before calling your rule. The
callback sees a copy of SET assignments only. `row.get` returns `None` for
an omitted column and `Some(Null)` for an explicit SQL NULL. Rejection
returns `Err(violations)` without I/O. Acceptance executes the original
bound update and returns `Ok(count)`, including zero when no rows matched.

**Returning other writes.** On PostgreSQL and regular SQLite 3.35+ tables,
`Update` and `Delete` support `returning` and `returning_columns` with bare
names. Read the updated or deleted rows using `Statement::all` (SQLite) or
`Conn::query_rows` (PostgreSQL). No match returns an empty result. The
low-level builders do not acquire a write guard by adding RETURNING.

`Table::update_get(conn, id, values)` and `PgTable::update_get` instead bind
one declared key with equality and decode the returned columns using the
descriptor. Use a real unique key; NULL and NaN are invalid. PostgreSQL
requires a key name of at most 63 ASCII bytes for these keyed RETURNING
methods. SQLite and ordinary reads keep their existing behavior. `None`
means no row was returned, including when a trigger suppresses the update,
not that no trigger ran. Multiple returned rows or a decoder rejection
roll back the write, using a savepoint inside an existing transaction.
The decoder should only decode. SQLite's `UPDATE OR ABORT` overrides
schema conflict policies; triggers can still have side effects or
explicitly roll back the transaction. SQLite RETURNING excludes later
AFTER-trigger changes.

`Table::delete_get(conn, id)` and `PgTable::delete_get` apply the same
guard and decode rules to return the removed row. Both need a nonempty
descriptor projection. A failed decode rolls back the delete and any
database cascades in its transaction. On either driver, `None` describes
the absence of a RETURNING row, not the absence of trigger effects.

**One portable value model.** `db.Value` is `Null`, `Integer(Int64)`,
`Real(Double)`, `Text`, or `Blob`. SQLite and PostgreSQL map their common types
onto it; MySQL `query_rows_typed` maps explicit `ColumnType`s (`Text`, `Int`,
`Real`, `Bytes`) onto it, while untyped table columns use generic UTF-8/Blob
decoding. `as_int` refuses non-integral, NaN, infinite, and out-of-range reals
instead of truncating. On SQLite, `Statement::bind` rejects `Real(NaN)`
with a one-based parameter position before changing bindings or storing an
unintended SQL NULL. Pass `Null` explicitly. Finite and infinite REAL
bindings and other database drivers are unchanged.

**Rows keep their columns.** `db.Row` is ordered and duplicate-safe: `get`
returns the first match, `get_all` returns every match, `at` reads by index.
A direct query selecting `a.id, b.id` from a join yields both values.

**Typed SQLite statement results.** `Statement::all_typed` uses a caller
decoder. Before calling it, SQLite typed statement reads and typed table
extraction reject malformed UTF-8 `TEXT` with `DbError::Decode` containing a
one-based column position, so replacement characters never reach the decoder.
Exact `BLOB` bytes are still returned unchanged. The older
`column_value`, `current_row`, `first` and `all` APIs keep their lossy text
behavior; project a `BLOB` when those raw bytes matter. If the decoder rejects
a row, the call raises `DbError::Decode("result_row=N")`, with a one-based
position in result order, and returns no partial array.

**SQLite statements own their lifecycle.** Manual `step` stays at `Done`
until `reset`, so an extra step does not repeat a finished write.
`execute`/`all`/`first` reset
the statement after use and on the error path. A reset failure never masks
the original error. A write can fail when the statement resets, even
after SQLite produces a provisional `RETURNING` row. If that happens,
`first` reports SQLite's reset error instead of returning the row.
Call `finalize` when done; a finalized statement
rejects `bind` and `reset` with `DbError::Bind` and `step` with
`DbError::Step`. The error describes the finalized statement rather than
the last unrelated SQLite operation. Closing the owning connection
also prevents an existing statement from running; it reports
`DbError::Open`. Still call `finalize` to release the native statement,
including if the connection is already closed.

**Connections are bounded.** Both pools count live connections and refuse
new loans when exhausted or closed. SQLite rolls back unfinished work before
returning a connection to its pool, or retires it if cleanup fails. Each SQLite
checkout has a distinct `Conn` even when it reuses the same native session.
Finalize statements before returning the loan; neither that `Conn` nor its
statements can execute after return, and a late `release` or `close` cannot
affect a newer borrower. The PostgreSQL pool keeps only reusable idle connections; open transactions,
possible partial responses and closed sockets cannot leak into a later loan.
SQLite pools for `:memory:` or the anonymous temporary database (`path=""`)
cap capacity at one: another native connection would open a different
private database. Named-file pools retain their configured capacity. The
[local fixture](../examples/sqlite_model/verify_pool_private.py) checks both
private database reuse and two simultaneous named-file loans with independent
SQLite readback.

**Each timeout has a scope.** SQLite sets a lock wait timeout. PostgreSQL has a
startup deadline and a separate server-side statement timeout; neither is a
total deadline for a client waiting on all query network I/O. MySQL/MariaDB
sets connector-level connect, read and write timeouts.

**The database enforces its own rules.** Writable SQLite opens verify that
SQLite has not fallen back to read-only access, then apply and verify
`PRAGMA foreign_keys=ON`, `journal_mode=WAL` (persistent file
databases), and `synchronous=NORMAL`. Memory and temporary databases keep
their native non-WAL modes; read-only opens do not apply write-mode
initialization. A failed setting closes the native handle and reports an
open error rather than returning a degraded session. A failed SQLite pool
acquire does not occupy a slot. For example, if a reader temporarily prevents
a rollback-journal database from entering WAL, retry after it releases. If
a file is read-only, use explicit `open_read_only` for reads or retry the
writable open once appropriate permissions for the database and its sidecars
are restored. The [local fixture](../examples/sqlite_model/verify_pool_open.py) verifies both
same-pool retries with real persisted data under a nonprivileged file owner.

## Type mapping

| Portable `Value` | SQLite | PostgreSQL (text OIDs) | MySQL |
|---|---|---|---|
| `Null` | SQL NULL | NULL | NULL (distinct from `''`) |
| `Integer` | INTEGER | int2/int4/int8, bool as 0/1 | parsed from text |
| `Real` | REAL | float4/float8 | parsed from text |
| `Text` | TEXT | text/varchar/char, numeric/timestamp/uuid/json exact text | text |
| `Blob` | BLOB | bytea hex or escape output | raw bytes with declared `Bytes`; `X'hex'` binds; `query_bytes`/`query_bytes_values` preserve NULL vs empty vs arbitrary bytes |

Exact decimal, date/time, boolean and JSON scalar types are still a proposal.
`@db.Value` has only `Null`, `Integer`, `Real`, `Text` and `Blob`; exact values
arrive as `Text`, and the application decides how to interpret them. See
[PRECISE-TYPES-DESIGN.md](PRECISE-TYPES-DESIGN.md).

Composite primary keys are implemented for SQLite two-integer keys only, using
`@db.Int64PairTable` and the generated `composite_table()` factory described
below. General composite-key APIs and composite keys for PostgreSQL and
MySQL/MariaDB are not implemented. PostgreSQL COPY and large-result streaming
are also not implemented: COPY is rejected and large results are materialized.
See [COMPOSITE-KEYS-DESIGN.md](COMPOSITE-KEYS-DESIGN.md) and
[POSTGRES-STREAMING-DESIGN.md](POSTGRES-STREAMING-DESIGN.md). Existing
single-key typed tables and one-shot query results are unchanged.

## Transactions

- SQLite: `Conn::transaction` runs `BEGIN IMMEDIATE` at the outer level. In
  an existing transaction (even a manual `BEGIN`), it uses a savepoint.
  Catch a nested error outside that call to continue the outer transaction.
  A released savepoint is not a commit. Do not issue transaction-control SQL
  inside callbacks; SQLite conflicts with `OR ROLLBACK` abort the entire
  transaction, not just the nested block. Catching such an error does not
  let the callback continue in autocommit mode. Wait until the callbacks
  unwind before using the connection again.
- PostgreSQL: `Conn::transaction` is async, tracks the `I`/`T`/`E` state, uses
  savepoints for nested calls, and rolls back out of a failed transaction.
  If rollback cleanup does not finish, only that connection is closed
  and the original error is preserved. A disconnected outer transaction
  cannot continue, and the connection is not reused.
- MySQL: `Conn::transaction` is synchronous and commits on return or rolls
  back when the callback raises, preserving the error; nested helper calls are
  rejected (`nested_transaction`), manual transaction control and
  implicit-commit SQL are outside its contract, and a failed rollback closes
  the connection. `Pool::transaction` borrows one connection. MySQL reports
  changed rows for updates (identical values return 0). Typed table batch
  helpers open their own transaction and cannot nest.

## Migrations

`@db.run` sorts by version, rejects duplicate supplied versions before
touching the database, and applies each step in its own transaction.
SQLite uses `main.schema_migrations` regardless of TEMP scratch tables. The
`schema_migrations` ledger records `version`, `name`, `checksum` (SHA-256 of the
SQL), and `applied_at`. Editing an applied migration is a `Modified` error;
a pre-checksum table is upgraded and backfilled. When a checked version
has multiple ledger records, the SQLite runner raises
`MigrationError::Db` without executing that step or later ones. Pending SQL
containing an embedded NUL fails before SQLite executes a statement in that
step; a truncated script cannot receive a migration receipt. Bound Text and
Blob values still retain NUL bytes.
Forward-only: a production rollback is a deploy decision, not an
automatic one.

`@db/postgres.migrate` applies the same `Array[@db.Migration]` over a
PostgreSQL `Conn`. The splitter skips empty and comment-only chunks and
recognizes explicit `E'…'` escape strings with newline continuations. This
does not change the SQL text used to compute each migration's checksum.
The ledger must have a `checksum` column. Empty checksums are backfilled;
changed SQL raises `Invalid`. A suppressed ledger write fails the step.
Server errors from a migration statement or ledger write retain their
`PgError::Server` SQLSTATE and message after rollback.
Leave transaction control to the runner. Statements that must run outside a
transaction are not suitable as migration steps.

**Read-only inspection.** `@db.migration_status(conn, steps)` and
`@db/postgres.migration_status(conn, steps, table~)` return the union of
supplied and recorded versions in ascending order. PostgreSQL accepts the
same optional table name as `migrate`. Each `MigrationStatus` has a version,
a name (local when available, otherwise recorded) and a `MigrationState`:

For strict forward deployment review, `@db.migration_forward_preview(steps,
ledger)` returns the pending suffix of a verified ledger prefix. It rejects
an unapplied lower migration followed by an applied higher one, as well as
changed, unverified or unknown applied history. Version numbers need not be
consecutive. Supply an ascending snapshot of version, name and checksum;
this check takes no lock, runs no SQL and does not change runner behavior.
SQLite applications can use `conn.migration_forward_preview(steps)`;
PostgreSQL and MySQL applications can use
`@postgres.migration_forward_preview(conn, steps, table=...)` and
`@mysql.migration_forward_preview(conn, steps, table=...)` (with matching
`migration_status`) to read the existing ledger once and apply the same
policy without creating the ledger, taking a lock, or executing SQL. MySQL has
the execution runner is unsupported in 1.x (MySQL DDL implicitly commits); the
SQLite snapshot CLI copy/rehearsal remains SQLite-only, and general
down/in-place apply is not promised.

- `Pending`: supplied only.
- `Unknown`: recorded only, even if the stored checksum is empty.
- `Unverified`: present in both, but the checksum is empty or NULL.
- `Verified`: the SHA-256 checksum of the exact SQL text matches.
- `Changed`: the recorded nonempty checksum differs.

A label or filename change does not affect verification. The report does
not inspect the physical schema. Duplicate input versions fail before I/O.
One ordered SELECT reads an existing ledger with `version`, `name` and
`checksum` columns. A missing table or checksum column, malformed rows or
duplicate recorded versions cause a typed error. Inspection never creates
a ledger, executes steps, backfills checksums or requests the runner's
writer or advisory lock. This is a snapshot, not a reservation: another
runner may commit after the read.

For a standalone SQLite check from a trusted checkout, use
[`shanhai.py migrate`](DEVELOPMENT-LOOP.md#preview-pending-sqlite-migrations)
against an explicit rollback-journal snapshot and the full list of SQL files.
Default preview opens only a private copy read-only and prints the verified
pending suffix as JSON. The separate [copy rehearsal](DEVELOPMENT-LOOP.md#apply-to-a-new-disposable-copy-after-review)
requires an explicit reviewed digest to run trusted SQL on a working copy and
publish a new file. Forward apply also prepares each final main-schema view
with the local SQLite runtime without executing it; an unreadable final view
prevents publication even if SQLite quick_check passes. It does not offer
in-place apply or rollback. The
[rename rehearsal example](../examples/sqlite_migrations/README.md#rehearse-reversing-a-column-rename-on-a-new-copy)
also verifies that a reversed version can be reviewed and reapplied on
another copy without consuming a later pending step; a compound forward
migration is refused rather than partly reversed. It also verifies that a generated
model's read-only diff disappears on reversal and returns on replay.

**Concurrency:** on an idle SQLite connection the runner acquires the
writer lock for ledger setup and again for each step. It rereads the version
under that lock before applying or backfilling it. Competing writers can
still hit the configured busy timeout. Inside a caller-owned transaction,
savepoints do not commit or refresh the outer snapshot.

PostgreSQL uses a transaction-scoped advisory lock (bigint key
`6001118308031088466`, ASCII SHANMIGR) for ledger setup and separately
for each step. All cooperating runners in the database share this lock,
even across schemas or custom ledger names. At READ COMMITTED, the checksum
query after the lock sees the previous runner's commit. Different steps
can interleave. Other migration tools that ignore the lock are not covered.
Use an idle READ COMMITTED connection for independent commits. An outer
transaction retains the lock and decides the final commit; REPEATABLE READ
and SERIALIZABLE snapshots do not refresh while waiting. Server lock and
statement timeouts still apply.

## PostgreSQL specifics

The PostgreSQL migration runner ignores one leading UTF-8 BOM for SQL
execution. The checksum still covers the original text, so adding or
removing a BOM from an applied migration changes its identity.

For a custom bound report, use `Conn::query_typed` with the existing
`@db.RowDecoder` trait, also used by SQLite's `Statement::all_typed`.
Rows retain the query's result order. An empty result stays empty;
a rejected row raises `PgError::Decode` instead of being dropped. Use
`Conn::query_optional_typed` to require zero or one result; more than one
row raises `PgError::Decode`. `PreparedQuery::query_typed` applies the same
row decoder when you explicitly reuse a prepared statement.

- Authentication: no challenge, cleartext, MD5 and SCRAM-SHA-256 over TCP.
- TLS: `SSLRequest` + standard-library async TLS; `Disable`/`Prefer`/`Require`/
  `VerifyFull` with system or custom roots.
- Extended protocol with `$1..$n` parameters and typed named rows.
- Message size capped at 64 MiB; a larger declared frame is a protocol error.
- `Conn::query_rows_binary` and `PreparedQuery::query_rows_binary` opt in to
  binary decoding for booleans, byte arrays, signed SQL integers, single- and
  double-precision floats, UUIDs (canonical lowercase text), and plain `oid`
  (unsigned decimal text, not the named `reg*` types).
  Default and typed-table queries use text results.
- [Verified SCRAM channel binding](#postgresql-scram-channel-binding) and
  [connection-owned prepared query caching](#postgresql-prepared-query-caching)
  are opt-in. There is no automatic per-pool prepared statement cache.
- `COPY`, `LISTEN`/`NOTIFY`, and streaming replication are not implemented.

## MySQL/MariaDB specifics

- The text adapter quotes string values, not identifiers, with
  `mysql_real_escape_string`. A failed escape or invalid length raises
  `MysqlError::Encode` before the driver sends a query.
- `Conn::prepare_parameter_count` asks MariaDB Connector/C to prepare trusted
  SQL, read the marker count, and close the statement. It does not execute SQL
  or bind values; normal query and execute calls still use the text protocol.
- NULL is distinguished from the empty string.
- `Conn::interpolate_values`/`execute_values`/`execute_values_with_insert_id`/
  `query_bytes_values` bind `@db.Value` safely (decimals, finite reals, escaped
  text, `X'hex'` blobs, `NULL`) on the text protocol; string helpers remain
  escaped quoted interpolation. Templates are trusted SQL with `?` and cannot
  parse literal `?` inside strings/comments.
- `Conn::query_bytes` and `query_bytes_values` return owned raw bytes:
  SQL `NULL` is `None`, empty bytes `Some(b"")`, arbitrary bytes preserved.
  `query_rows_typed` applies explicit `ColumnType` decoding (`Text` strict
  UTF-8, `Int`/`Real` decimal parsing, `Bytes` as `Blob`); `decode_cell`
  reports malformed values as `Decode(column~)`.
- `Conn::query_map` applies a caller decoder to positional text rows after
  draining later results; `execute_with_insert_id` returns affected count and
  optional connector ID together (`(0L, None)` for a row set).
- `@mysql.Table[T]` provides typed CRUD, batch, upsert, existence checks, and
  shared `@db.Filter` helpers (`list_filter`/`count_filter`/`update_filter`/
  `delete_filter`) over shared `TableSchema`/`ColumnType` declarations; see
  [the capability matrix](#typed-table-capability-matrix) for differences
  (changed-row update counts, MariaDB `RETURNING` requirement, and
  `update_get`/`delete_get`/`insert_get_atomic` unsupported in 1.x).
- `Conn::transaction`, `transaction_result`, and bounded `Pool` provide
  synchronous transactions and loans; nested helper calls are rejected.
- `render_table_source` reads `information_schema` for base tables; unsupported
  types/generated/composite shapes raise `IntrospectionError`.
  `migration_status`/`migration_forward_preview` are read-only; the MySQL
  migration execution runner is unsupported in 1.x (MySQL DDL implicitly
  commits).
- A routine's first result determines the return value. Later results are
  consumed; their errors are reported. Connect/read/write timeouts are
  connector-level. `NO_BACKSLASH_ESCAPES` is unsupported.

## Testing

- Unit and protocol tests: SQLite in memory; PostgreSQL message encoders and
  splitter pinned byte for byte.
- Live tests: PostgreSQL and MariaDB can run against a local test service.
  If the endpoint is configured with `SHANHAI_PG_*` or `SHANHAI_MYSQL_*`,
  connection failure fails the suite. With no configuration a missing default
  development service can be skipped; a test count alone is not evidence of
  a live connection.
- SQLite: `RETURNING` needs 3.35 or newer (2021). `libsqlite3` is loaded at
  run time, so an older host fails when the statement runs, not at build
  time. The tests read `sqlite_version()` and skip with a printed reason.
- The database CI job pins Ubuntu 24.04 (system SQLite 3.45.x), provisions
  PostgreSQL 16 and MariaDB 10.11, and runs the SQLite, PostgreSQL, and
  MariaDB driver packages. Other branch workflows and local runs need their
  own configured test services for equivalent evidence.
- Coverage is a regression gate, not a flat 80%: CI fails when a package drops
  more than 0.5 pp below `scripts/ci/coverage-baseline.txt`. The coverage job
  provisions PostgreSQL 16, Redis 7, and MariaDB 10.11 plus a dedicated MySQL
  handler database, and measures from one instrumented test pass. Several
  packages still sit under 80% (`db/postgres` 41.4, `server/tls` 33.3, `quic`
  8.4), which a flat 80% gate does not permit. `moon check --deny-warn` is a
  merge gate.

### Generate a typed model from SQLite

STRICT `WITHOUT ROWID` tables with exactly two nonnullable integer
primary-key columns can export a SQLite-only
`composite_table()` factory. Operations bind both keys in the declared
primary-key order. Generated VIRTUAL and STORED non-key columns are
available on reads but are not accepted in typed insert or update assignments.
Run `python3 -B examples/sqlite_model/verify_composite.py`
to see actual CLI output compiled and consumed in a disposable SQLite file.

For a native SQLite 3.37+ STRICT table, `@sqlite_codegen.render_table_source`
can derive a MoonBit record, decoder and typed table factory from the
catalog. Supported VIRTUAL and STORED generated non-key columns stay in the read
projection and are excluded from typed assignments. The SQLite factory names the inspected table as `main.<table>`.
Use its exact lowercase catalog spelling: a lowercase lookup is not a way
to export a table declared with mixed case. Choose a nonreserved MoonBit row
type name; names such as `String` and `Int64` cannot be declared as records
and are rejected by the shared generator.
SQLite catalog readers name their metadata fields explicitly, so
the connection's result-label settings do not change the generated source.
Native generation prepares a quoted read without executing it; the generated
SQLite typed factory safely reads and writes supported lowercase keyword or
literal names. Read-only view generation still uses the shared bare-name
projection contract and refuses literal-valued labels; expose the actual
column via an alias before exporting a view. See the
[typed model example](../db/sqlite_codegen/README.mbt.md).
`moon run examples/sqlite_model/generate --target native` prints
the model and `moon test examples/sqlite_model --target native` exercises
the generated factory against an in-memory table. PostgreSQL and MySQL expose
matching live-connection introspection through
`@postgres.render_table_source(conn, name, table~)` and
`@mysql.render_table_source(conn, name, table~)`; both use the shared
`@db/schema_codegen` renderer and raise `IntrospectionError`/row-source errors
for unsupported types, generated columns, composite keys, or non-base tables.
See [SQLite codegen](../db/sqlite_codegen/README.mbt.md) and the capability
matrix above. The generator itself writes no files or database objects.
`python3 -B scripts/load/db_codegen_loopback.py` closes the live
PostgreSQL/MySQL loop against disposable servers (configured by
`SHANHAI_PG_*` / `SHANHAI_MYSQL_*`): it creates a supported table per backend,
renders the source through `examples/db_codegen_probe`, verifies
`moon check --target native --deny-warn` accepts it and a byte-stable
`moon fmt` result, then removes the tables and temporary package. The
`database drivers (live)` CI job runs it.
The file-backed check, `python3 examples/sqlite_model/verify.py`, creates
its own database, verifies the CLI export matches preview bytes without
changing the database, and compiles that file unchanged before independently
reading back the typed MoonBit writes. Main-schema discovery and generated
writes ignore a normal same-name TEMP scratch table, verified on the
disposable database connection with the scratch row left intact. Its generated `STRICT WITHOUT ROWID`
model returns the deleted record for an explicit primary key. If a decoder
rejects another deletion, the model confirms the record was retained, then
uses upsert to show that a no-op preserves it and a selective update changes
only its body. For a table declaring primary-key ON CONFLICT REPLACE,
`insert_many_strict` rejects a duplicate explicit key, rolls back the
partial batch and retains the previous row. A subsequent two-row import
round-trips nonempty and empty blobs through the generated decoder. Python
confirms all three final rows and their exact blobs on disk.
Two generated models also share a single pooled transaction: the example
passes a new project's key to its note insert. In a separate transaction,
a note with no matching project triggers SQLite's foreign-key check and
rolls back the project insert as well. For optional work inside that same
SQLite loan, call `conn.transaction` on the borrowed connection. It creates
a savepoint. Catch the optional operation's foreign-key error outside the
nested callback so its writes roll back, then finish and commit the required
work in the outer transaction. Enable `PRAGMA foreign_keys = ON` on each
connection before beginning the transaction. Run
`python3 -B examples/sqlite_model/verify_freshness.py` to rehearse a migration
on a reviewed copy, inspect the stale model's read-only `--diff`, and compile
the regenerated export.
That model reads the added column's default and updates it through
`Table::update_get`; Python independently verifies the persisted value and
migration ledger. The original snapshot and model stay unchanged. For
existing files the example uses `@db.Conn::open_read_only`; it does not
create a missing database or set write-mode pragmas. SQLite WAL sidecar
requirements still apply when opening a WAL database.


For a report that needs a matching count and page, run `Table::count_where`
and `Table::list_where` on the same read-only connection in one short SQLite
read transaction. Execute `BEGIN DEFERRED` before the count, reuse the same
predicates, and `COMMIT` after reading the page; on error roll back and
close the reader. Do not mix this manual transaction with transaction callback
control. With a WAL database, the count establishes a snapshot that the page
can still read after another connection commits. The file-backed verifier
demonstrates this interleave and confirms that the next read sees the new
row. Separate requests do not automatically share a snapshot.
