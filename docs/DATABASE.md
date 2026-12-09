# Database layer

Status: **SQLite and PostgreSQL are first-class; MySQL/MariaDB is supported
through its text protocol.** The design goal is production correctness —
parameterized SQL, bounded pools, explicit transactions, and errors that say
what happened — not a query DSL.

## Runtime model: sync vs async

**`db` (SQLite) and `db/mysql` are synchronous.** Every call blocks the calling
thread, and there is no async wrapper. They must not be used on a
high-concurrency request path: one slow query or one locked database stalls the
worker, not just the request. The SQLite busy timeout defaults to 5 s and the
MySQL connect/read/write timeouts default to 5 s, so a dead server fails rather
than hanging forever, but a blocking call is still blocking.

**`db/postgres` is asynchronous** and is the driver to use on request paths.
Its pool and transactions are async; its `statement_timeout` bounds server-side
work.

## Packages

| Package | Transport | Runtime |
|---|---|---|
| `db` | SQLite via `dlopen`'d `libsqlite3` | synchronous |
| `db/postgres` | PostgreSQL protocol v3 in MoonBit | asynchronous |
| `db/mysql` | MySQL text protocol via `dlopen`'d `libmariadb` | synchronous |
| `db.migrate` | versioned SQL steps over `db.Conn` | synchronous |

## Design principles

**Values are parameters, always.** SQLite uses prepared statements; PostgreSQL
uses the extended query protocol (`Parse`/`Bind`/`Execute`/`Sync`); MySQL
escapes and quotes values in the text protocol. The `Select`/`Insert`/`Update`/
`Delete` builders only ever place a parameter where a value goes. The sole
caller-supplied text that reaches SQL is an identifier, validated as
`[A-Za-z_][A-Za-z0-9_]*` (dotted segments allowed).

**One portable value model, shared by SQLite and PostgreSQL.** `db.Value` is
`Null`, `Integer(Int64)`, `Real(Double)`, `Text`, or `Blob`. SQLite and
PostgreSQL map their common types onto it; MySQL does not use `Value` at all
(see the capability matrix). `as_int` refuses non-integral, NaN, infinite, and
out-of-range reals instead of truncating.

## Capability matrix

The three drivers do not share one abstraction. What each one accepts and
returns:

| Capability | `db` (SQLite) | `db/postgres` | `db/mysql` |
|---|---|---|---|
| Parameter type | `db.Value` | `db.Value` via `Param::of_value`, or `Param` directly | `Array[String]` (text only) |
| Returns typed rows | yes, `db.Row` with `Value` | yes, `db.Row` with `Value` | no, positional `Array[Array[String?]]` |
| Query builder (`Select`/`Insert`/`Update`/`Delete`) | yes, `?` placeholders | yes, `$n` placeholders | no (a `Sql` with `?` placeholders can be passed to `Conn::interpolate`, but the values must already be strings) |
| Typed CRUD (`Table`) | `db.Table` | `db/postgres.PgTable` | no |
| Binary columns | `Blob` | `Blob` (`bytea`) | no; `Decode` error, cast to hex |
| Transactions helper | yes, sync | yes, async with savepoints | no, issue SQL |
| Pool | yes, sync | yes, async | no |
| Runtime | synchronous | asynchronous | synchronous |

`db/postgres` is the only driver with an async runtime. `db` and `db/mysql`
block the calling thread and must not be used on a high-concurrency request
path (see "Runtime model" above).

**Rows keep their columns.** `db.Row` is ordered and duplicate-safe: `get`
returns the first match, `get_all` returns every match, `at` reads by index.
A joined `SELECT a.id, b.id` yields two values.

**Statements own their lifecycle.** `execute`/`all`/`first` reset a statement
after use and on the error path. A statement can be run repeatedly without a
manual reset, and a reset failure never masks the original error.

**Connections are bounded.** SQLite `Pool` and PostgreSQL `Pool` track live
connections, not just idle ones. They raise `Exhausted` at the cap rather than
blocking the single-threaded event loop, drop closed or in-transaction
connections on release, and refuse acquisition after `close`.

**Time is bounded.** SQLite sets `busy_timeout`; PostgreSQL sets a server-side
`statement_timeout`; MySQL sets connect/read/write timeouts. A slow or dead
server cannot hold the process forever.

**The database enforces its own rules.** SQLite opens with
`PRAGMA foreign_keys=ON`, `journal_mode=WAL` (file databases), and
`synchronous=NORMAL`.

## Type mapping

| Portable `Value` | SQLite | PostgreSQL (text OIDs) | MySQL |
|---|---|---|---|
| `Null` | SQL NULL | NULL | NULL (distinct from `''`) |
| `Integer` | INTEGER | int2/int4/int8, bool as 0/1 | parsed from text |
| `Real` | REAL | float4/float8 | parsed from text |
| `Text` | TEXT | text/varchar/char, numeric/timestamp/uuid/json exact text | text |
| `Blob` | BLOB | bytea text form | text (limitation) |

## Transactions

- SQLite: `Conn::transaction` runs `BEGIN IMMEDIATE`, commits on return, and
  rolls back on any raised error.
- PostgreSQL: `Conn::transaction` is async, tracks the `I`/`T`/`E` state, uses
  savepoints for nested calls, and rolls back out of a failed transaction.
- MySQL: no helper in this package; issue `START TRANSACTION`/`COMMIT`/
  `ROLLBACK` explicitly.

## Migrations

`db.migrate` sorts by version, rejects duplicates before touching the
database, and applies each step in its own transaction. `schema_migrations`
records `version`, `name`, `checksum` (SHA-256 of the SQL), and `applied_at`.
Editing an applied migration is a `Modified` error; a pre-checksum table is
upgraded and backfilled. Forward-only: a production rollback is a deploy
decision, not an automatic one.

**Concurrency:** the SQLite runner is intended for one writer at a time. Run
migrations from a single deployment job, not from every instance. PostgreSQL
advisory locks and MySQL `GET_LOCK` are the natural next step for multi-runner
deploys.

## PostgreSQL specifics

- Authentication: trust/peer, cleartext, MD5, SCRAM-SHA-256 (live-tested).
- TLS: `SSLRequest` + standard-library async TLS; `Disable`/`Prefer`/`Require`/
  `VerifyFull` with system or custom roots.
- Extended protocol with `$1..$n` parameters and typed named rows.
- Message size capped at 64 MiB; a larger declared frame is a protocol error.
- Patches, `COPY`, `LISTEN`/`NOTIFY`, binary result formats, SCRAM channel
  binding, and cross-request prepared-statement caching are not implemented.

## MySQL/MariaDB specifics

- Text protocol with `mysql_real_escape_string`; values are never interpolated
  by the caller.
- NULL is distinguished from the empty string.
- Connect/read/write timeouts are set at connect.
- Values are text; `bytea` and other binary columns cannot be read through the
  text protocol. A column that is not valid UTF-8 raises
  `MysqlError::Decode(column~)` instead of being replaced with U+FFFD; cast the
  column to hex in the query to read it. `NO_BACKSLASH_ESCAPES` is unsupported.
- No pool or transaction helper; prefer PostgreSQL for new networked
  deployments.

## Testing

- Unit and protocol tests: SQLite in memory; PostgreSQL message encoders and
  splitter pinned byte for byte.
- Live tests: PostgreSQL 16 and MariaDB when reachable, overridable with
  `SHANHAI_PG_*` and `SHANHAI_MYSQL_*`. A missing server skips loudly (the test
  count does not lie); a protocol failure fails the run.
- CI runs the `db` job with PostgreSQL and MariaDB service containers so the
  live paths execute on every push.
- Coverage target: 80% per package; `moon check --deny-warn` is a merge gate.
