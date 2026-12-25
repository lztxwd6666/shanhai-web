# shanhai/db

A SQL data-access layer that speaks each database's own wire protocol or C
ABI, with no third-party MoonBit dependency. SQLite, PostgreSQL, and
MySQL/MariaDB all provide synchronous or asynchronous `Table[T]` typed CRUD
over the shared `TableSchema` declaration; MySQL uses client-side typed value
encoding over its text protocol. A declaration can call
`with_writable_columns` to retain read-only columns in its projection;
all three `from_schema` adapters honor that explicit subset.

> **Runtime model.** This package and `db/mysql` are **synchronous**: a call
> blocks the calling thread, and the SQLite busy timeout defaults to 5 s.
> Neither must be used on a high-concurrency request path — a slow or locked
> database stalls the worker. `db/postgres` is the asynchronous driver and is
> the one to use there. For occasional writes, the [Linux SQLite reservation
> example](../examples/sqlite_isolated_write/README.md) keeps SQLite off the HTTP event
> loop. Each server process admits at most one write and one read worker,
> without queuing excess work. This is application-level isolation, not a
> different driver or a claim about MySQL.

## SQLite

`libsqlite3` is resolved with `dlopen` at first use: no headers at build time,
no `-lsqlite3` at link time.

```moonbit nocheck
let conn = Conn::memory()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
let insert = conn.prepare("INSERT INTO users (name, age) VALUES (?, ?)")
insert.execute([Text("ada"), Integer(36L)])
let select = conn.prepare("SELECT id, name FROM users WHERE name = ?")
let row = select.first([Text("ada")])          // Row?
```

- **Prepared statements only** for anything a request supplies. `prepare`
  compiles only the first SQLite statement and reports `Prepare` when
  there is no SQL to compile. Use `exec` for scripts and pragmas (SQL
  up to 16 MiB). Both reject embedded NUL in SQL text before SQLite sees
  any statement (`Prepare` or `Step` respectively). Bound Text and Blob
  values keep their bytes, including embedded NUL.
  SQLite raw row access (including `column_value`, `current_row`, `first`,
  and `all`) retains its lossy UTF-8 compatibility behavior for TEXT;
  select `CAST(column AS BLOB)` if exact legacy bytes are needed.
- **Checked preparation.** Use `Conn::prepare_one` for trusted application
  SQL that should contain exactly one statement. Like `prepare`, it rejects
  embedded NUL before compilation and accepts only whitespace, empty
  semicolon separators and complete comments in the uncompiled tail. It never prepares a second
  statement. SQLite may apply effects while compiling the first one,
  including if the tail is later rejected. This is not a security
  boundary; keep binding data as parameters.
- **One `Value` type** (`Null` / `Integer` / `Real` / `Text` / `Blob`) with
  strict accessors: `as_int` refuses fractional, NaN, and out-of-range reals;
  `as_bool` understands `0/1`, `t/f`, and `true/false`. SQLite's prepared
  binding rejects `Real(NaN)` with `DbError::Bind` and a one-based parameter
  position before replacing any bindings, because SQLite otherwise converts
  NaN to NULL. Bind `Null` explicitly. Finite and infinite REAL values retain
  their native SQLite representation.
- **`Row` keeps every column.** It is ordered, addressable by index
  (`at`) or name (`get`, `get_all`), so two joined `id` columns do not collapse.
  Prefer the row accessors when labels can repeat.
- **Statements reset themselves** after `execute`/`all`/`first` (and on the
  error path), so one prepared statement can be run repeatedly. Call
  `finalize` when done; binding, resetting or stepping a finalized statement
  reports a typed lifecycle error. Closing a connection also stops
  previously prepared statements from running; still finalize them
  to release their native resources. Manual `step` stays at `Done`
  until you reset; another step never reruns the completed statement.
  Typed SQLite reads, including `Table` and `Int64PairTable`, reject
  malformed UTF-8 TEXT before calling the decoder with a one-based column
  `DbError::Decode` diagnostic. Invalid bytes cannot silently become
  replacement characters in a generated row. Atomic typed RETURNING writes
  roll back on that error; BLOB bytes and valid TEXT are unchanged.
  If a decoder rejects a row, `all_typed` returns no partial result and raises
  `DbError::Decode("result_row=N")` with the one-based result-order position.
  For a typed lookup that allows zero or one row, use `optional_typed`.
  It returns `None` for no match and raises `DbError::Decode` on a second
  match before calling the decoder. `one_typed` still returns the first match.
  Do not use a decode error to undo a write: use a transaction for that.
- **Transactions** via `Conn::transaction`. The outer call runs
  `BEGIN IMMEDIATE`. Nested calls use savepoints: catch an inner error outside
  the nested call to keep the outer work. A successful inner call does not
  commit independently. If SQLite rolls back the entire transaction (for
  example, on an `ON CONFLICT ROLLBACK` constraint), further work raises
  `DbError::Step` until the callbacks unwind. Subsequent transactions can
  use the connection again.
- **Opening is production-shaped by default:** writable connections reject
  SQLite's automatic read-only fallback and enable and verify
  `PRAGMA foreign_keys=ON`, `journal_mode=WAL` for persistent file
  databases, and `synchronous=NORMAL`, with the configured busy timeout.
  Memory and temporary databases keep their native non-WAL journal modes.
  If initialization fails (for example, a reader prevents a file from
  entering WAL), the driver closes the native handle and reports `DbError::Open`
  instead of lending a connection with different settings. Read-only opens
  do not apply these write-mode PRAGMAs. A closed connection reports
  `Open("connection is closed")` rather than passing a zero handle into SQLite.

`Pool` is bounded by a live-connection counter (not just the idle list), drops
closed connections on release, refuses acquisition after `close`, returns the
body's value from `run`, and caps a `:memory:` or empty-path (`path=""`)
temporary pool at one connection because each connection would otherwise get
a different private database. Named-file pools keep their configured capacity.
Return a loan once to its originating pool, preferably via `run`, and
finalize statements before
returning it. Each checkout has its own `Conn`: a returned loan cannot run
SQL, close a later loan, or release it. The **native** connection (including
its private memory or temporary database) can be reused. Unfinished
transactions are rolled back before reuse; a failed rollback retires the
connection. Loans still out
when the pool closes remain counted until returned. A failed writable open
returns `PoolError::Open` without consuming a live or idle slot; retry after
the underlying initialization issue is resolved. Run
`python3 -B examples/sqlite_model/verify_pool_open.py` for a disposable
file with an independent rollback-journal reader, failed initial loan, and
successful same-pool WAL transaction after the reader releases. The fixture
also checks a pre-existing WAL file made read-only by its owner: explicit
read-only access still works, writable opens consume no pool slots, and a
retry after restoring owner-write permission on its database file and WAL
sidecars commits successfully. Run the permission fixture as an ordinary
nonprivileged file owner. An open-mode check is not a guarantee that every
future write or sidecar access will succeed.

Run `python3 -B examples/sqlite_model/verify_pool_private.py` to verify that
each empty SQLite path is private, an anonymous temporary pool preserves one
database after a loan is returned, and a named-file pool keeps two loans
sharing the same persisted rows.

### Reading duplicate column labels

`Statement::first` returns a `Row` and resets the statement. On that row,
`get("id")` returns the first match and `get_all("id")` returns all matches
in result order. If you need a name-keyed map, call `row.to_map()`; duplicate
labels collapse to the last value. Use `stmt.row_map()` only when manually
stepping a statement and a current row is available. It applies the same
lossy conversion.

```mbt check
///|
test "read duplicate SQLite column labels without losing values" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let stmt = conn.prepare(
    "SELECT book.id, shelf.id FROM (SELECT 7 AS id) AS book CROSS JOIN (SELECT 12 AS id) AS shelf",
  )
  defer stmt.finalize()
  let row = stmt.first([]).unwrap()
  assert_eq(row.get("id"), Some(@db.Integer(7L)))
  assert_eq(row.get_all("id"), [@db.Integer(7L), @db.Integer(12L)])
  assert_eq(row.to_map().get("id"), Some(@db.Integer(12L)))

  stmt.bind([])
  assert_eq(stmt.step(), @db.StepResult::Row)
  assert_eq(stmt.row_map().get("id"), Some(@db.Integer(12L)))
}
```

### Query builder and typed tables

```moonbit nocheck
///|
let sql = Select::new("users")
  .columns(["id", "name"])
  .where_eq("name", Text("ada"))
  .order_by("id", Asc)
  .limit(10)
  .to_sql() // Sql { text, params }

///|
let stmt = conn.prepare(sql.text)

///|
let rows = stmt.all(sql.params) // Array[Row]

///|
let users = Table::new(
  name="users",
  id_column="id",
  columns=["id", "name", "age"],
  decode=decode_user,
)

///|
let user = users.find(conn, Integer(1L)) // User?

///|
let id = users.insert(conn, [("name", Text("ada")), ("age", Integer(36L))])
```

Every value is a parameter. The only caller text that reaches SQL is an
identifier, validated as `[A-Za-z_][A-Za-z0-9_]*` (dotted segments allowed);
an injection-shaped name is a `DbError::Invalid`, not a statement.
`Insert` and `Update` take **bare**, distinct assignment targets even when the
table is schema-qualified. Repeating a name with different case is a duplicate.

SQLite `Table` and `Int64PairTable` treat each validated name as an identifier,
including columns named `current_date` or `null`. This applies to projections,
keys, filters, write targets and `RETURNING`. Typed reads preserve SQLite's
result naming policy (including the `short_column_names` and
`full_column_names` PRAGMAs) without exposing newly generated brackets as
labels. Raw statements and shared SQL builders keep their existing output;
their `Question` style also serves MySQL.

### Filtered reads and writes

`find(conn, key)` returns `None` for no match and decodes only a single
match. A nonunique match raises `DbError::Invalid` before decoding; use
`list_where` to read a nonunique column.

Reuse a predicate list for typed reads and writes. A search endpoint can
return one page and its total without loading the other matching rows:

```moonbit nocheck
///|
let filters : Array[Predicate] = [
  Ge("age", Integer(18L)),
  Like("name", Text("A%")),
]

///|
let page = users.list_where(conn, filters, limit=20, offset=0)

///|
let total = users.count_where(conn, filters)
```

`list_where` orders by the primary key before applying a nonnegative limit
and offset. Offset requires a limit. `count_where` counts every matching row,
including rows with null columns. For a yes/no answer instead, call
`users.exists_where(conn, filters)`. It uses `SELECT 1 ... LIMIT 1` without
ordering, reading the descriptor's projection or calling its decoder.
These are separate queries, not an atomic snapshot. An empty predicate
list means no filter on reads; guarded writes still reject it. Use
`IsNull` / `IsNotNull` to test SQL NULL.

For custom queries, `Select::where_pred` adds one predicate and
`Select::where_all` adds a list. The builders copy `In` values as they
capture each predicate, so reusing an input array does not change a query
already built. `to_count_sql` keeps the filters and their bindings,
dropping ordering and pagination. For ordinary selects it also
drops the projection.

Use `Select::new("members").columns(["team", "region"]).distinct()` to
return each team/region pair once. With `distinct()`, `to_count_sql` counts
these same unique rows, including combinations containing NULL, not the
underlying records. The default `*` compares whole rows. PostgreSQL requires
ordering a distinct query only by projected columns; the builder does not
check that database-specific rule.

`Update` and `Delete` accept a `Predicate` when `=` is not enough:

```moonbit nocheck
///|
let sql = Update::new("users")
  .set("deleted_at", Text("now"))
  .where_pred(IsNull("deleted_at"))
  .to_sql()
// UPDATE users SET deleted_at = ? WHERE deleted_at IS NULL
```

`Predicate` has ten operators: `Eq`, `Ne`, `Gt`, `Ge`, `Lt`, `Le`, `Like`,
`In`, `IsNull`, `IsNotNull`. Values stay parameters and columns stay
identifiers, so a predicate cannot become SQL injection. Several predicates on
one statement combine with `AND`. The original `Select::where_*` helpers
use this same vocabulary.

SQLite and PostgreSQL place NULLs differently in a default sort. On
SQLite 3.30+ and PostgreSQL, use
`order_by_nulls("due", Asc, nulls_first=false)` to put them last, or pass
`nulls_first=true` to put them first. This appends a source sort and can be
combined with ordinary `order_by` tie-breakers, but not `order_by_output`.
Counts still omit sorting and pagination. MySQL does not support this
option, even when rendering with Question placeholders.

### Joining tables

```moonbit nocheck
///|
let joined = Select::new("members")
  .left_join("tickets", "members.id", "tickets.owner_id")
  .columns(["members.id", "tickets.id"])
  .where_eq("members.tenant", Integer(7L))
```

Use `inner_join` for matches only, or `left_join` to keep unmatched left rows
with NULLs on the right. Each join compares one pair of `table.column`
references for equality. The left table must already be in the query; the
right must be the newly joined table. A schema prefix is allowed on the
table declaration, not in the two references. Unaliased table names must be
distinct across schemas, ignoring ASCII case. Raw ON clauses are not accepted.

Use `inner_join_as` or `left_join_as` to join the same table in another role:

```moonbit nocheck
///|
let chain = Select::new("staff")
  .left_join_as("staff", "boss", "staff.boss_id", "boss.id")
  .left_join_as("staff", "chief", "boss.boss_id", "chief.id")
  .columns(["staff.id", "boss.id", "chief.id"])
```

Use `Select::from_as("staff", "employee")` to alias the source table
itself, then refer to `employee.id` in projections, filters and joins
instead of `staff.id`. A source alias follows the same name and collision
rules as incoming aliases. Counts retain this alias and the same filters.

The second argument names only the incoming table. Use this name instead of
its original table name in the right reference, later joins and other column
references. Choose a bare nonreserved ASCII identifier of at most 63 bytes.
Aliased queries require all visible table names to be unique after ASCII
case folding and comparison of the first 63 bytes. Result column labels
are unchanged with `columns`; the example returns up to three values
under `id`.

Use `columns_as` to name each result separately on SQLite and PostgreSQL:

```moonbit nocheck
///|
let staff_and_boss = Select::new("staff")
  .left_join_as("staff", "boss", "staff.boss_id", "boss.id")
  .columns_as([("staff.id", "staff_id"), ("boss.id", "boss_id")])
```

Supply every projected column as a `(source, label)` pair. Qualified
source names are allowed, but labels must be bare ASCII identifiers,
unique ignoring ASCII case. Labels are quoted and retain their spelling
for `Row::get`. Dollar rendering limits them to 63 bytes. Call `columns`
to restore the ordinary projection. `group_by` does not support
`columns_as`. To sort by these exact output names, use
`order_by_output("boss_id", Asc)`. Repeated output sorts run in call order
and support DISTINCT and pagination. To keep unmatched rows at the end
regardless of the engine's default, use
`order_by_output_nulls("boss_id", Asc, nulls_first=false)` (SQLite 3.30+
and PostgreSQL). It takes the same exact labels, including grouped results,
and can be combined with ordinary output sorts. Don't mix output sorts with
source sorts. Counts validate the output order but omit sorting and pagination.

A WHERE filter on the joined table can remove unmatched rows. Use
`left_join_as_filter` with a qualified `Filter` to put the predicate in ON
and preserve left rows that have no qualifying child. ON parameters bind
before WHERE parameters. See the [open-notes report](../examples/sqlite_open_notes/README.md)
for a grouped SQLite example.
`to_count_sql` counts joined rows, not unique members; select just
`members.id` and use `distinct()` to count distinct members. When both
columns are named `id`, `row.get_all("id")` returns both values in order.

### Combine two explicit projections

`Select::union_all_sql(other, order=...)` combines two `columns_as`
selections with matching output labels in the same order and compatible
SQL types. Duplicates are retained; parameters bind left branch then
right branch, and branch limits remain local. Optional outer `order`
uses exact output labels. Without it, row order is unspecified. The
[SQLite receipt history](../examples/sqlite_receipt_history/README.md)
verifies the normal read-only report; other engines are not live-verified
for this operation.

### Grouped aggregates

```moonbit nocheck
///|
let grouped = Select::new("sales")
  .where_eq("tenant", Integer(7L))
  .group_by(["team", "region"], aggregates=[
    ("rows_n", CountAll),
    ("gross", Sum("amount")),
  ])
  .having("rows_n", AtLeast, Integer(2L))
  .order_by_output("rows_n", Desc)
  .order_by_output("team", Asc)
  .order_by_output("region", Asc)
  .limit(10)

///|
let page = grouped.to_sql()

///|
let total = grouped.to_count_sql() // Number of groups, not sales.
```

`CountAll` includes every row. `Count(column)`, `Sum`, `Avg`, `Min` and
`Max` take a column name and ignore NULL inputs. Supply at least one key
and one named aggregate. By default all keys precede the aggregate results.
Use `columns` to select a subset of keys by exact spelling; never project an
ungrouped field. To sort by output, pass an exact aggregate alias or the
last segment of a projected key: use `"team"` for `"sales.team"`.
`order_by_output` resolves the sort from the declared projection, not the
spelling of the name the database returns. It doesn't rename grouped
results; PostgreSQL still folds unquoted labels to lowercase. Use
`order_by` instead if you need to sort by a grouping key you didn't project.

Aggregate aliases are bare names and may not collide with key labels or
other aliases, ignoring ASCII case. With Dollar placeholders, each key's
final segment and every aggregate alias must fit 63 ASCII bytes so
PostgreSQL does not truncate them. SQLite's length behavior is unchanged.
Grouped queries reject `distinct()`. Aggregate types follow the database.

`having` takes an exact aggregate alias and one of `Equal`, `NotEqual`,
`GreaterThan`, `AtLeast`, `LessThan` or `AtMost`. The example compares
`COUNT(*) >= ?` rather than a column called `rows_n`. Repeated comparisons
use AND. WHERE values are bound before HAVING values, regardless of call
order. Both the page and the total exclude groups below the threshold.

Use an integer for counts and a number for sums and averages. Match the
database's result type; for example, compare an integer sum to an integer
on PostgreSQL. NULL and nonfinite thresholds are rejected. To filter
on the aggregate's NULL result itself, use `having_null("gross")` or
`having_not_null("gross")`. For a sum, this separates groups with no known
amount from groups with a known amount, including zero. Unlike `where_null`,
it does not remove input rows. Both methods use exact aggregate labels,
combine with other HAVING tests using AND, and do not bind a value.

For one report across all matching rows, use `aggregate` instead of
`group_by`:

```moonbit nocheck
///|
let total = Select::new("sales")
  .where_eq("account", Integer(7L))
  .aggregate([("n", CountAll), ("gross", Sum("amount"))])
```

The projection contains only the named aggregates. Empty input returns one
row: COUNT is zero and SUM, AVG, MIN and MAX are NULL. HAVING on a scalar
aggregate report is only accepted with `Dollar` (PostgreSQL) placeholder
style; `Question` style requires an explicit `group_by`, because SQLite
rejects HAVING without GROUP BY, and rejects `having`, `having_null`, and
`having_not_null` with `DbError::Invalid`. `to_count_sql` counts the
resulting unpaged report (zero or one), not the matching source records.
Do not mix `aggregate` with ordinary projection or DISTINCT.

Add `count_distinct("customer", label="buyers")` to a grouped or
table-wide report to count unique non-NULL customers alongside other
measures. Called on a plain select, it starts a table-wide report.
On a grouped report, use its label with `having` or `order_by_output` like
any other named aggregate. A table-wide report has no `group_by`, so
HAVING is accepted there only with `Dollar` placeholder style. This is a per-column count; `Select::distinct` still
deduplicates complete projected rows.

Use `count_matching(filter, label="open_n")` to count qualifying rows
without excluding them from other measures. It renders a conditional count;
NULL predicates do not count, and an empty scalar input returns zero. The
filter binds in projection order before JOIN and WHERE parameters. A HAVING
clause on that label repeats the measure's bound filter before the threshold.
The [SQLite job-count report](../examples/sqlite_job_counts/README.md)
compares total, open and overdue counts against independent queries.

### Grouped filters

Use `Filter::pred` for a leaf, `Filter::any` for OR, `Filter::all` for AND,
and `negate` for NOT. A group is one condition alongside any earlier or later
filters. `Select`, `Update` and `Delete` all accept `where_filter`:

```moonbit nocheck
///|
let active = Filter::any([
  Filter::pred(Eq("role", Text("owner"))),
  Filter::pred(IsNull("disabled_at")),
])

///|
let scoped = Filter::all([Filter::pred(Eq("tenant", Integer(7L))), active])

///|
let sql = Select::new("users").where_filter(scoped).to_sql()
// SELECT * FROM users WHERE (tenant = ? AND (role = ? OR disabled_at IS NULL))
```

`Table` and `PgTable` also accept the same expression directly. For example,
`users.exists_filter(conn, scoped)` asks whether tenant 7 has any active
users without counting or decoding them. Use `exists_filter_sql("users", scoped)`
to render the bounded query, or `users.list_filter(conn, scoped, limit=20)`
and `users.count_filter(conn, scoped)` to page and count matching rows.
`update_filter(conn, values, scoped)` and `delete_filter(conn, scoped)` return
affected counts and reject invalid expressions before executing SQL.

The constructors copy their input arrays. Empty groups are errors, not
unconditional matches. Rendering allows 32 group levels and 1,024 child
expressions across the statement, counting repeated subtrees each time.
Database-specific limits still apply. NOT preserves SQL's NULL semantics.

### Atomic batch inserts

`Table::insert_many` takes a nonempty array of rows in the same format as
`insert`. Each row must have the same nonempty list of declared columns in
the same order. It returns the affected count, not generated keys.

```moonbit nocheck
///|
let inserted = users.insert_many(conn, [
  [("name", Text("Ada")), ("age", Integer(36L))],
  [("name", Text("Ben")), ("age", Integer(42L))],
])
```

`Insert::batch_sql` renders one multi-row INSERT. The SQLite helper uses
at most 999 bound values, including all rows. It rolls back the batch on
a failed or skipped row, even with schema policies FAIL or IGNORE. Inside
an existing transaction it uses a savepoint; a schema conflict policy of
ROLLBACK can still abort the entire transaction. The default also retains
schema REPLACE, which can remove a conflicting existing row.

Choose `Table::insert_many_strict(conn, rows)` to use `INSERT OR ABORT`
instead. Conflicts raise an error without replacing existing rows or
rolling back the caller's transaction. It has the same input, limit and
return value as `insert_many`. Triggers can still alter rows, suppress
inserts, or roll back the entire transaction explicitly. Split larger
inputs into separate calls within an outer transaction if they must
commit together.

### Updating distinct integer keys

`Table::update_many` takes a nonempty array of `(Int64, changes)` pairs.
Each row supplies the same nonempty, ordered list of declared non-key
columns. The key itself need not appear in the projection.

```moonbit nocheck
///|
let changed = users.update_many(conn, [
  (7L, [("name", Text("Ada"))]),
  (9L, [("name", Text("Ben"))]),
])
```

`Update::batch_sql` snapshots the bound values, with the key last. The
helper runs one prepared UPDATE repeatedly in input order, with at most
999 parameters per execution. Every key must affect exactly one row or
the batch rolls back. On success it returns the affected count. Inside
a transaction it uses a savepoint. SQLite's `UPDATE OR ABORT` overrides
schema conflict policies, but a trigger can still roll back the entire
transaction. SET targets cannot be the key or any of `rowid`, `_rowid_`
and `oid`, even if explicitly declared.

### Upserting by key

Use `Table::upsert` on a regular SQLite table (3.24+). The declared
`id_column` must have a single-column PRIMARY KEY or unconditional UNIQUE
constraint or index. Supply the key explicitly; NULL and NaN are rejected.

```moonbit nocheck
///|
let values = [("id", Integer(7L)), ("name", Text("Ada")), ("age", Integer(36L))]

///|
let changed = users.upsert(conn, values, action=UpdateColumns(["name"]))
```

A new row receives all three values. A conflict on `id` updates only `name`,
leaving the old age intact. Use `action=DoNothing` to keep the entire existing
row. The result is an affected count (normally one, zero for a skipped row),
not a generated key. Update names must be a nonempty, duplicate-free list
of inserted non-key columns. The SQLite statement uses `INSERT OR ABORT`
to override schema-level REPLACE or IGNORE on unrelated constraints.

### Returning the inserted row

`Insert` can return the row it just wrote:

```moonbit nocheck
///|
let sql = Insert::new("users")
  .set(["name"], [Text("ada")])
  .returning_columns(["id", "created_at"])
  .to_sql()
// INSERT INTO users (name) VALUES (?) RETURNING id, created_at
```

`returning_columns` takes the whole list, and an empty list renders no
`RETURNING` clause. `returning("id")` is the one-column shorthand.

A table whose every column is generated by the server has no column list to
insert, so `default_values` renders `INSERT INTO t DEFAULT VALUES`:

```moonbit nocheck
///|
let sql = Insert::new("audit")
  .default_values()
  .returning_columns(["id"])
  .to_sql()
// INSERT INTO audit DEFAULT VALUES RETURNING id
```

`default_values` cannot be combined with `set` or `row`; mixing them is a
`DbError::Invalid`.

### Returning updated or deleted rows

On regular SQLite tables (3.35+) or PostgreSQL, `Update` and `Delete` can
return one bare column with `returning` or several with `returning_columns`.
Each call replaces the previous list; an empty list clears it.

```moonbit nocheck
///|
let sql = Update::new("users")
  .set("name", Text("Ada"))
  .where_eq("id", Integer(7L))
  .returning_columns(["id", "name"])
  .to_sql()

///|
let stmt = conn.prepare(sql.text)
defer stmt.finalize()
let rows = stmt.all(sql.params)
```

Use `all`, not `execute`, to collect the rows. UPDATE returns the updated
values and DELETE returns the removed values. No match means no rows;
do not rely on result order. SQLite does not include changes made by AFTER
triggers. These low-level builders still affect every row without a filter.

### Guarded writes

`Table::new` uses `columns` as both the read projection and the list of
allowed assignments for `insert`, `insert_many`, `insert_many_strict`,
`insert_get`, `insert_get_atomic`, `insert_validated`, `upsert`, `update`,
`update_get`, `update_many`, `update_where`, `update_where_validated` and
`update_filter` and `update_filter_validated`.
Use the exact declared spelling. Even an explicitly assigned key must appear
in `columns`; `id_column` alone only enables key-based operations. With
`columns=[]`, reads still select `*` but no assignments are allowed and
`insert_get` has nothing to return. Predicates may still filter on columns
outside the projection.

`update_where` and `delete_where` write through a predicate and return
SQLite's change count. An ordinary matching UPDATE still counts when the
assignment leaves every value identical:

```moonbit nocheck
///|
let changed = users.update_where(
  conn,
  [("name", Text("ada")), ("version", Integer(2L))],
  [Eq("id", Integer(1L)), Eq("version", Integer(1L))],
)
// 1 on the first write, 0 once someone else has moved the version on
```

A version predicate can distinguish an accepted write from a stale version
in a table that does not suppress writes. Neither method accepts an empty
predicate list, because an unguarded write would target the entire table.
`update` and `delete` remain as shorthands for a single primary-key
predicate.

`users.update_get(conn, id, values)` uses the declared key and columns to
return the updated row through the table's decoder (SQLite 3.35+). The
key must be non-NULL and not NaN; use a unique key in the schema. No row
returned gives `None`, which can also mean a trigger suppressed the write.
It does not imply no trigger ran. Multiple returned rows or a decoder
rejection roll back the write; a caller-owned transaction uses a savepoint.
Decoders should only decode. SQLite uses `UPDATE OR ABORT` to override
schema conflict policies, but a trigger can explicitly roll back the
transaction. SQLite RETURNING excludes later AFTER-trigger changes.

`users.delete_get(conn, id)` uses the same key checks and transaction
rules to return the removed row. It needs at least one declared result
column, cannot delete without a key, and returns `None` if no row is
returned. Decoder rejection rolls back database changes inside the
transaction, including cascades.

`Table::insert` returns the SQLite rowid, not necessarily the declared key.
Pass an empty assignment list (`table.insert(conn, [])`) to insert a
row using only database defaults.
Use it only on rowid tables. If a constraint or trigger skips the insert,
it raises `DbError::Step` rather than returning a previous insert's rowid.
Use `insert_get` for a `WITHOUT ROWID` table or a typed key.

`insert_get` returns the inserted row itself, so a server-generated key and
every DEFAULT column come back without a second query:

```moonbit nocheck
///|
let user = users.insert_get(conn, [("name", Text("ada"))]) // User
```

`insert_get` needs SQLite 3.35 or newer (2021), the version that added
`RETURNING`. `libsqlite3` is loaded at run time, so an older host reports the
error when the statement runs rather than at build time; the `insert` path
does not use `RETURNING` and keeps working.

Choose `insert_get_atomic(conn, values)` to require exactly one
decoded row before committing the insert. A missing result or decoder
rejection rolls back the insert and its transactional effects. Inside
a caller's transaction the helper uses a savepoint. It uses `INSERT OR ABORT` to override schema conflict policies; triggers can still
explicitly roll back the outer transaction, and `RETURNING` does not
include later AFTER-trigger changes. The decoder should only decode.
`insert_get` and `insert_validated` keep their existing behavior.

### Opt-in write validation

Use the pure rules from `lztxwd6666/shanhai-web/validation` to check supplied
fields before an `insert_get`-style write. For example:

```moonbit nocheck
///|
let result = users.insert_validated(conn, [("name", Text("ada"))], validate=row => {
  let error = match row_text(row, "name") {
    Some(name) => @validation.string_length(["name"], name, min=2, max=50)
    missing => @validation.required(["name"], missing)
  }
  [error].filter_map(issue => issue)
})
```

Return an empty array to accept. Otherwise, the result is `Err(violations)`
in callback order without touching the database. The callback sees a copy
of supplied values only, before defaults. Use `row.get` to distinguish a
missing field from `Some(Null)`. The accepted result is `Ok(decoded_row)`
and requires SQLite 3.35+. Malformed assignments fail before the callback.
As with `insert_get`, database and decode failures raise `DbError`.

`users.update_where_validated(conn, changes, predicates, validate~)` checks
a partial update. Only SET fields appear in the callback's copy, not WHERE
values or the stored row. A missing field is unchanged; `Some(Null)` means
set it to SQL NULL. A nonempty list of violations prevents the write.
On success, `Ok(count)` reports affected rows, including zero for a stale
optimistic lock. An empty predicate list is invalid even with a validator.

For grouped eligibility, use `update_filter_validated(conn, changes, filter, validate~)`.
It has the same SET-only validation and freezes the bound SQL before the
validator runs. See the [review queue example](../examples/sqlite_review_queue/README.md).

A table descriptor uses bare names for its columns and key. A qualified
name can still appear in a filter or identify the table itself (`main.users`).

## PostgreSQL

`db/postgres` implements protocol v3 in MoonBit over the async socket; no
`libpq`. See its README.

## MySQL / MariaDB

`db/mysql` loads a compatible client library at run time and speaks the text
protocol with a synchronous `Conn`, bounded `Pool`, transactions, typed
parameters (`interpolate_values`, `execute_values`, `query_bytes_values`),
binary-aware result decoding (`query_rows_typed`/`ColumnType`), typed
`Table[T]` CRUD with shared `@db.Filter` helpers, schema codegen
introspection, and read-only migration status and pending-prefix preview. Differences from SQLite/PostgreSQL are recorded in
the [database capability matrix](../docs/DATABASE.md#typed-table-capability-matrix)
and [MySQL README](mysql/README.mbt.md).

## Migrations

`db.run` applies versioned SQL steps in order. On an idle connection it
uses a writer transaction for ledger setup and one per step. Each step
checks its version after taking the writer lock, so a concurrent runner's
committed work is not replayed. Lock waits are bounded by `busy_ms`.
An existing outer transaction retains control of the final commit.
Do not start, commit or roll back transactions from inside a migration step.
Each row records the SHA-256 of the SQL it ran, so editing an applied migration
is a `Modified` error instead of silent drift; a pre-checksum table is upgraded
and backfilled in place. If a checked version has multiple records in a
legacy ledger, the runner raises `MigrationError::Db` at that step instead
of picking one record. (`db.order` validates the supplied list without
touching the database.)

`migration_status(conn, steps)` reads an existing ledger once, even on a
query-only connection. It never creates or upgrades a table, executes
migration SQL or backfills checksums. Missing tables or checksum columns
raise `MigrationError::Db`. It returns a `MigrationStatus` per version in
ascending order. The local name wins when available. Its `MigrationState`
is `Pending` (local only), `Unknown` (ledger only), `Unverified` (empty
or NULL checksum), `Verified` (matching SQL) or `Changed` (different SQL).
Only exact SQL checksums are compared, not labels or physical schema.
`MigrationStatus::from_rows` performs the same comparison without I/O
given `order(steps)` and ledger rows ordered by version, each containing
version, name and checksum in that order.

`Conn::migration_forward_preview(steps)` only reports pending steps after a
verified applied prefix. PostgreSQL and MySQL expose the same read-only status
and pending-prefix checks through `@postgres.migration_status` /
`@postgres.migration_forward_preview` and `@mysql.migration_status` /
`@mysql.migration_forward_preview`; the MySQL execution runner is unsupported in 1.x
(MySQL DDL implicitly commits). From a checkout,
[`shanhai.py migrate`](../docs/DEVELOPMENT-LOOP.md#preview-pending-sqlite-migrations)
uses that check on an explicit local SQLite snapshot and migration SQL files
without applying or rolling back by default. Its opt-in copy rehearsal
uses a distinct, new destination and an explicit review digest; it is not an
in-place apply or rollback command.

For an explicit typed one-to-many relation, see the generated
[Project/ProjectNote loader](../examples/sqlite_model/project_note_test.mbt.in).
It performs one bound LEFT JOIN with distinct aliases, decodes through both
generated row codecs, and groups ordered results into parents with child
arrays (including empty arrays). The existing real SQLite fixture verifies
the persisted join independently. There is no implicit relation DSL or
claim of live PostgreSQL/MySQL parity.


`Int64PairTable[T]` is a SQLite-only typed descriptor for two ordered
integer primary-key columns. Use it with a database-enforced composite
primary key. `find`, `insert`, `update`, and `delete` accept both key
values; writes return SQLite's change count, not a rowid. By default,
all projected non-key columns can be assigned. Use `with_writable_columns`
to derive a descriptor with a smaller assignment set and the same read
projection. Generated SQLite models use it to exclude computed fields.
The existing
`Table[T]` and shared `TableSchema[T]` remain single-key APIs.


SQLite `Conn::transaction_decide` accepts explicit `Commit` and `Rollback`
decisions on one connection. A nested operation uses a savepoint, so a
released savepoint does not commit the enclosing transaction. An explicit
nested rollback returns its value after undoing that savepoint.
