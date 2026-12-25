# PostgreSQL COPY and large-result streaming — design note (T08)

Status: **proposal only; not implemented.** The PostgreSQL driver already
supports row-visiting queries, but COPY streams are rejected
(`db/postgres/query.mbt`: `COPY streams are not supported`), and large results
are materialized through `query_rows` / `query_typed`. This note records the
compatibility decision and acceptance bar before streaming/COPY work starts.

## Problem

Large imports and exports currently materialize rows in memory through
`query_rows` / `query_typed` (arrays), while `Conn::query_visit` offers a
callback-shaped visitor for read-side streaming. Bulk loading a large table
through `COPY ... FROM STDIN` is unavailable, and a long export cannot use
`COPY ... TO STDOUT`. Applications that need bounded memory must either chunk
SQL manually or maintain their own protocol access, outside Shanhai's pool,
transaction, and error handling.

## Compatibility decision

**Keep current one-shot APIs unchanged.** Add opt-in, connection-scoped
streaming entry points:

- **Read streaming:** document and test the existing `query_visit`-style
  callback path as the supported bounded-memory reader; add a typed visitor or
  iterator-like callback if needed, but do not make `query_rows` lazily return
  rows. Row callbacks run while the connection reads DataRow messages; the
  callback must not start another query on the same connection. Errors raised
  by the callback abort the query and leave the connection unusable/closed as
  documented.
- **COPY IN:** `Conn::copy_in(sql, reader)` accepting a bounded chunk source
  callback (`async () -> Bytes?`) or an explicit body reader; data is chunked
  into CopyData messages with CopyDone/CopyFail handling. The caller owns the
  SQL statement (`COPY table (...) FROM STDIN ...`); no table-name builder or
  value interpolation is added.
- **COPY OUT:** `Conn::copy_out(sql, sink)` invoking a chunk sink for CopyData
  payloads until CopyDone; the sink is backpressured so memory stays bounded.
- **Pools/transactions:** expose only on an explicitly acquired `Conn` (or
  inside `Pool::run`); a failed/aborted COPY closes or marks the connection
  unhealthy rather than returning it to the pool. Existing transaction rules
  apply, including rollback and cancellation behavior.
- Copy binary format parsing/encoding is out of scope; both text and binary
  COPY are opaque byte streams to the driver. The caller chooses format clauses
  in the SQL statement and validates data if needed.

No new dependency is introduced; protocol messages use the existing
`protocol.mbt` encoder/decoder and bounded frame handling.

## Required semantics

1. **Bounded memory:** only one protocol frame/chunk plus configured buffer
   (default <= 64 KiB, capped) is retained; an arbitrarily large stream never
   accumulates the whole body.
2. **Backpressure and cancellation:** a slow source/sink pauses protocol
   progress without dropping bytes; cancellation sends `CopyFail` (COPY IN) or
   stops reading and drains/closes safely (COPY OUT), with a typed error and
   connection cleanup.
3. **Server errors:** ErrorResponse during COPY is surfaced as the typed
   `PgError` server error; subsequent ReadyForQuery state is not left corrupt.
4. **Protocol sequencing:** COPY IN/OUT only when idle outside an active
   extended-protocol result; `COPY` in the simple protocol path is accepted
   only by the new APIs, and existing `query`/`query_rows` still reject it
   explicitly.
5. **Row visitor:** rows are delivered in wire order with correct NULL vs
   empty values; a callback failure aborts promptly; partial row count is
   never reported as success; the connection's transaction state is preserved
   or the connection is marked failed.
6. **Typed decoding:** if a typed visitor is added, decode errors follow the
   existing `RowDecoder` failure policy and never silently skip rows.
7. **Security/limits:** no SQL text is built from caller identifiers by the
   streaming helper; chunk lengths are checked against protocol limits; error
   messages never echo raw row/body bytes.

## Acceptance targets

- Local live PostgreSQL 16 loopback tests (existing disposable CI service):
  copy a multi-megabyte generated CSV/TSV payload into a temporary table and
  verify exact row/byte count via independent SQL; copy out and compare bytes
  exactly; test empty stream, large rows, server-side error (bad column type,
  constraint violation), client source failure, and cancellation; verify pool
  connection quarantine and transaction rollback.
- Read-streaming tests with a query returning more rows than a small memory
  budget, callback ordering, NULL/empty distinction, callback error aborting
  the query, and connection state after abort.
- Existing protocol tests/fuzz gates stay green; new codec cases cover
  CopyData/CopyDone/CopyFail boundaries and invalid sequences.
- Documentation (`db/postgres/README.mbt.md`, `docs/DATABASE.md`,
  `COMPATIBILITY.md` scope, `CHANGELOG.md`, `ROADMAP.md`) and full native/
  release gates pass.

## Open questions to decide before implementation

1. API shape for the source/sink: sync or async callbacks, chunk size
   configuration, and whether to accept `Bytes` chunks or `BytesView`.
2. Whether to expose a typed streaming visitor in the first slice or keep
   callback `@db.Row`/raw chunks only.
3. Connection failure policy after callback cancellation: always discard the
   lease vs. attempt a protocol resync (discarding is the safe default).
4. Target version: additive 1.x minor (recommended) and whether PostgreSQL
   only or shared streaming concepts for MySQL/SQLite later.
