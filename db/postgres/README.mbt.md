# shanhai/db/postgres

A PostgreSQL client that speaks the frontend/backend protocol directly. No
`libpq`, no C binding: the wire protocol, MD5, and SCRAM-SHA-256 are implemented
in MoonBit, so nothing needs to be installed on the host beyond the server
itself.

```moonbit nocheck
let conn = Conn::connect(user="app", password="...", database="app")
let rows = conn.query("SELECT id, body FROM notes ORDER BY id")
for row in rows {
  println(row[0])   // Some("1")
}
let affected = conn.execute("UPDATE notes SET body = 'x' WHERE id = 1")
conn.close()
```

## Authentication

| Method | State |
|---|---|
| `AuthenticationOk` (trust/peer) | supported |
| Cleartext password | supported |
| MD5 | supported (legacy; PostgreSQL ≤ 9.x) |
| SCRAM-SHA-256 | supported, verified against a live PostgreSQL 16 |
| SCRAM-SHA-256-PLUS (channel binding) | not implemented — see below |

SCRAM is the only scheme a modern server offers by default, and it is the one
verified end to end here: PBKDF2-HMAC-SHA256 derives the salted password, HMAC
produces the client proof, and the server's signature is checked before the
connection is used. Channel binding (`SCRAM-SHA-256-PLUS`) is not implemented;
the client advertises only `SCRAM-SHA-256`, which every server accepts.

## What is implemented

- Startup, `ParameterStatus`, `BackendKeyData`, `ReadyForQuery` status tracking.
- Simple query (`Q`) → `RowDescription` / `DataRow` / `CommandComplete`, with
  SQLSTATE surfacing as `PgError::Server`.
- `execute` returns the affected-row count from the completion tag.
- Values are text-format strings with `None` for NULL. Type OIDs are not mapped
  to typed values yet; the text form is exact and is what most callers want
  first.

## What is deliberately not here

- **The extended-query protocol** (`Parse`/`Bind`/`Execute`). It buys binary
  parameters and prepared-statement reuse; the simple protocol is the smaller
  correct core, and a caller that needs casts writes them in SQL (`$1::int`).
- **TLS.** `SSLRequest` requires a client-side TLS handshake; `server/tls` is a
  server binding. This is tracked in the roadmap with the HTTP client, which
  needs the same client handshake.
- **`LISTEN`/`NOTIFY`** and streaming replication.

## Verified

`live_test.mbt` connects to a real server when one is reachable (default
`127.0.0.1:5432`, overridable with `SHANHAI_PG_*`), runs a query, a NULL, a DDL
round trip, and checks that a missing table surfaces SQLSTATE `42P01`. When no
server is reachable the test skips; a reachable server that rejects the
credentials also skips, but a protocol error fails the run.
