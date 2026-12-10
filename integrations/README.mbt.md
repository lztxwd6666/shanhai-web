# shanhai/integrations

The seam between packages that must not know about each other.

`web` must not import `db` and `db` must not import `web` — the layer graph is
one-directional. When something needs both, it lives here.

## Database errors → HTTP

```moonbit nocheck
///|
async fn main {
  @web.register_error_mapper(@integrations.db_to_http)
  // now a handler may simply write:
  //   let row = stmt.first([])          // raises DbError
  // and a missing database becomes 503 for the client
}
```

| Mapper | Error | Status |
|---|---|---|
| `db_to_http` | `DbError::Unavailable` | 503 |
| `db_to_http` | `DbError::Open`/`Prepare`/`Step`/`Bind`/`Decode`/`Invalid` | 500, detail logged not sent |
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
