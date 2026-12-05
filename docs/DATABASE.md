# Database and cache design

Status: **design + roadmap.** SQLite ships today; PostgreSQL, MySQL, and Redis
are planned (see [ROADMAP.md](ROADMAP.md), Phase 7).

## What exists

`db/` is a SQLite driver: `dlopen`-based, prepared statements, one `Value` type,
transactions, and typed accessors. It proves the shape and the FFI discipline
that the other drivers will reuse.

## Design principles

**Speak the native interface, don't wrap another client.**
Each driver talks to the database's own client library (`dlopen`'d) or, where no
library is available, the wire protocol directly. Shanhai does not depend on a
third-party MoonBit client, and does not depend on a C development package at
build time.

**One `Value` model across drivers.**
`db.Value` is the portable row value: `Null`, `Integer`, `Real`, `Text`, `Blob`.
A driver maps its native types onto this and nothing else crosses the public API,
so application code that reads `row.get("id").as_int()` is database-agnostic.

**Parameters are always bound.**
No string interpolation of values into SQL, in any driver. `exec` exists only for
DDL and pragmas. This is the injection boundary and it lives in the API shape,
not in a convention.

**The driver owns the connection, the application owns the pool.**
Drivers expose `Conn` (open/close/prepare/execute). Pooling, health checks, and
per-request acquisition belong to an application-level `db.Pool` because the right
policy depends on the request lifecycle — which the driver does not know.

## PostgreSQL

No `libpq` on the target host, so the driver implements the **frontend/backend
protocol** (v3) itself:

| Step | Work |
|---|---|
| Startup | `StartupMessage` with user/database/parameters |
| Auth | `AuthenticationOk`, `CleartextPassword`, **`MD5Password`**, **`SCRAM-SHA-256`** (the default since PG 10; needs HMAC-SHA256 + PBKDF2 + Base64, all implementable with `util` primitives) |
| Simple query | `Query` -> `RowDescription`/`DataRow`/`CommandComplete` |
| Extended query | `Parse`/`Bind`/`Describe`/`Execute`/`Sync`, with `$1..$n` parameters |
| Types | Map OIDs to `Value`; text mode first, binary mode for integers later |
| Errors | `ErrorResponse` fields (severity, SQLSTATE, message, detail) |

TLS is `SSLRequest` + the existing `server/tls` client path (a client handshake
is a planned addition to that package).

Risks to retire early: SCRAM's channel binding (skip initially, document it),
`numeric`/`timestamp` text parsing, and `LISTEN`/`NOTIFY` (deferred).

## MySQL / MariaDB

`libmariadb.so.3` is present, so the driver is a `dlopen` binding in the same
shape as the SQLite one:

- `mysql_init` / `mysql_real_connect` / `mysql_close`
- `mysql_stmt_prepare` / `mysql_stmt_bind_param` / `mysql_stmt_execute` /
  `mysql_stmt_fetch` (the prepared-statement API, not the text `mysql_query`
  path)
- `mysql_stmt_result_metadata` for column names and types
- `mysql_error` / `mysql_stmt_error` for messages

Notes: `libmariadb` is wire-compatible with MySQL and is the more permissively
licensed client, so it is the binding target. `caching_sha2_password` (MySQL 8
default) is handled by the client library, which is the main reason to bind
rather than implement the protocol.

## Redis

No `hiredis` on the host, and Redis's protocol is small enough to own:

- **RESP2/RESP3** encoding (`*n\r\n$len\r\n...`) and decoding, in a pure package.
- Connection over `@socket.Tcp` from the async runtime; optional AUTH and SELECT
  on connect.
- Command surface by use case, not exhaustively:
  - cache: `GET`/`SET`/`SETEX`/`DEL`/`EXISTS`/`INCR`
  - expiry: `EXPIRE`/`TTL`/`PERSIST`
  - collections: `HSET`/`HGET`/`HGETALL`, `LPUSH`/`LRANGE`, `SADD`/`SMEMBERS`
  - pub/sub: `SUBSCRIBE`/`PUBLISH` for cross-process notifications
  - distributed lock: `SET key val NX PX ms` + compare-and-delete via Lua
- A `redis.Pool` on top, sharing the pool design with `db.Pool`.

Owning the protocol means no C dependency, no `dlopen`, and a driver that works
on `wasm` alongside native once the runtime's socket support lands there.

## Cache layer

A framework-level cache, not just a Redis client:

- `cache.Cache` trait: `get`, `set(key, value, ttl)`, `delete`, `get_or_load`.
- Backends: in-process LRU (no dependency, for single-process deployments) and
  Redis (for multi-process).
- Use in handlers as a middleware-friendly helper: `req.cache()` or an injected
  `Cache` in app state.
- Cache keys are namespaced by the app and include a schema version, so a
  deploy can invalidate without flushing the shared Redis.

## Session store

The signed-cookie session shipped in Phase 1 keeps state on the client. A
server-side store is planned on top of `cache.Cache`: the cookie carries only an
opaque id, the store holds the data, and logout deletes it. This is the shape
most applications want once sessions carry more than an id.

## Migrations

A migration runner, not a DSL:

- Versioned SQL files (`001_init.sql`, `002_add_index.sql`).
- A `schema_migrations` table recording applied versions.
- `moon run -- db migrate` applies pending files in a transaction each.
- Down migrations are optional; the runner is deliberately "forward only" so
  production rollbacks are a deploy decision, not an automatic one.

## Phasing

| Phase | Deliverable |
|---|---|
| 7a | `db.Pool`, typed row decoding, SQLite concurrency tests |
| 7b | Redis RESP client + `redis.Pool` + `cache.Cache` with LRU backend |
| 7c | PostgreSQL wire protocol: startup, MD5, simple query, extended query |
| 7d | SCRAM-SHA-256, type OID mapping, TLS |
| 7e | MySQL/MariaDB `dlopen` binding |
| 7f | Migrations, session store on `cache.Cache` |

Each phase follows the repository's quality gates: `--deny-warn` clean,
byte-exact protocol tests, and a driver test against a real server when one is
available locally.
