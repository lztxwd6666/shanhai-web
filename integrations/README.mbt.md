# shanhai/integrations

The seam between packages that must not know about each other.

`web` must not import `db` and `db` must not import `web` — the layer graph is
one-directional. When something needs both, it lives here.

## Database errors → HTTP

Register the SQLite mapper at startup with
`@web.register_error_mapper(@integrations.db_to_http)`. It maps a
`DbError` that escapes a request handler. It does not turn a failure to
open the database during startup into an HTTP response.

For a connection opened inside a handler, a missing SQLite file is not
necessarily an error: `@db.Conn::open` can create it in an existing writable
directory. If the parent directory is missing, the resulting `DbError::Open`
maps to a generic `500`. The `503` from this mapper is for
`DbError::Unavailable`, such as when the SQLite library cannot be loaded.

```mbt check
///|
test "register a mapper for SQLite request errors" {
  @web.register_error_mapper(@integrations.db_to_http)
  match @web.map_error(@db.DbError::Open("could not open the file")) {
    Some(@web.HttpError::Internal(message)) =>
      assert_eq(message, "database error")
    _ => fail("expected a generic internal error")
  }
  match @web.map_error(@db.DbError::Unavailable) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("expected 503 for an unavailable driver")
  }
}
```

| Mapper | Error | Status |
|---|---|---|
| `db_to_http` | `DbError::Unavailable` | 503 |
| `db_to_http` | `DbError::Open`/`Prepare`/`Step`/`Bind`/`Decode`/`Invalid` | 500, generic response |
| `pg_to_http` | `PgError::Io`/`Auth` | 503 |
| `pg_to_http` | `PgError::Server` with SQLSTATE `23505` | 409 |
| `pg_to_http` | `PgError::Server` with SQLSTATE `57014` | 504 |
| `pg_to_http` | `PgError::Server` with SQLSTATE `40*`/`08*` | 503 |
| `pg_to_http` | other `PgError::Server` | 500 |
| `pg_to_http` | `PgError::Protocol`/`Invalid`/`Decode` | 500 |
| `pg_pool_to_http` | `PoolError::Open`/`Exhausted`/`Closed` | 503 |
| `mysql_to_http` | `MysqlError::Unavailable`/`Connect` | 503 |
| `mysql_to_http` | `MysqlError::Query`/`Encode` | 500 |
| `sqlite_pool_to_http` | `PoolError::Open`/`Exhausted`/`Closed` | 503 |

`register_db_error_mappers()` registers all five at once.

Modelled on the same seam a mature framework needs for cache, auth, and mail
drivers; each gets a mapper here rather than an import in `web`.

## Explicit SQLite transactions in a handler

Use `sqlite_transaction_handler(pool, callback)` when one synchronous handler
should borrow a SQLite connection for its entire transaction. Return
`Commit(response)` or `Rollback(response)` explicitly; the HTTP status does
not decide the transaction outcome. A response is released only after that
action succeeds. The adapter rejects streams and upgrades before commit and
does not store the connection on the request. Keep the loan inside the
callback and let the handler return a fully buffered response.

The [SQLite inventory example](../examples/sqlite_unit_of_work/README.md)
runs this adapter over loopback HTTP, exercises explicit commit and business
rollback with one pooled connection, and checks persisted inventory and
receipts with an independent SQLite reader.

Use `postgres_transaction_handler` for the PostgreSQL pool's asynchronous
callback. It has the same explicit response decision and buffered-response
restriction, and returns the business rollback response only after the pool
confirms cleanup. Do not retain the connection or issue manual transaction
control inside the callback.

`mysql_transaction_handler` adapts a synchronous MySQL callback with an
explicit `Commit(response)` or `Rollback(response)` decision. HTTP status
does not decide the outcome, and only a buffered response can be returned.
The callback holds one pool loan; do not retain it or issue SQL that ends
the transaction. Use transactional tables. Connector calls still block.

### Request transaction handler behavior matrix

All three handlers take an explicit `Commit(response)` or `Rollback(response)`
decision independent of HTTP status, return only a fully buffered response,
and keep the connection loan inside the callback. Their pool primitives and
cleanup failure modes differ and are fixed by the linked tests:

| Backend / handler | Pool primitive | Commit / business rollback | Deferred stream or upgrade | Callback error | Loan return and cleanup failure | Tests |
|---|---|---|---|---|---|---|
| SQLite `sqlite_transaction_handler(pool, callback)` (sync) | `Pool::transaction_decide` (`BEGIN IMMEDIATE` top-level) | `Commit` / `Rollback` return the value only after SQLite accepts the statement | Rejected for both decisions with `SqliteTransactionHandlerError::DeferredResponse`; the transaction rolls back | Propagated unchanged; rows roll back; the pool keeps the loan idle | Successful commit/rollback/deferred rejection returns one idle loan (`pool.idle_count() == 1`); a connection with unfinished work is cleaned up or retired by the pool | [handler test](sqlite_transaction_handler_test.mbt), [pool decisions](../db/transaction_decision_test.mbt) |
| PostgreSQL `postgres_transaction_handler(pool, callback)` (async) | `Pool::transaction_result` | `Ok` commits; business `Err` rolls back and is returned only after rollback confirms an idle session | Rejected for both decisions with `PostgresTransactionHandlerError::DeferredResponse` before a decision returns | Propagated unchanged; rollback cleanup failure raises `PgError::Io("transaction_rollback_unconfirmed")` and the response is not returned | Confirmed rollback returns the loan to the pool; an unconfirmed rollback retires the closed session (`pool.live_count() == 0`) and raises explicitly | [handler unit tests](postgres_transaction_handler_wbtest.mbt), [live pool cleanup](../db/postgres/pool_transaction_result_live_test.mbt) |
| MySQL `mysql_transaction_handler(pool, callback)` (sync) | `Pool::transaction_result` | `Ok` commits; business `Err` rolls back and is returned after connector acknowledgement | Rejected for both decisions with `MysqlTransactionHandlerError::DeferredResponse`; the transaction rolls back | Propagated unchanged; rollback failure closes the connection and raises | Confirmed transaction returns the loan; an unconfirmed rollback replaces the loan and raises `MysqlError::Query("transaction_rollback_unconfirmed")`, with the next query on a fresh loan succeeding | [live handler test](mysql_transaction_handler_live_test.mbt), [live pool cleanup](../db/mysql/transaction_result_live_test.mbt) |

The MariaDB integration fixture runs only when
`SHANHAI_MYSQL_HANDLER_TEST_DATABASE` names a dedicated disposable database
on loopback (the CI coverage job creates a separate one from the `db/mysql`
test database). It drops and recreates its table at the start of a run, so
repeated runs are safe, then leaves the table for fixture inspection; do not
point it at an application database. Connection settings use
`SHANHAI_MYSQL_USER`, `SHANHAI_MYSQL_PASSWORD`, and `SHANHAI_MYSQL_PORT`.
