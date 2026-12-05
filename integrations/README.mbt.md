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

| `DbError` | status |
|---|---|
| `Unavailable` | 503 Service Unavailable (retryable) |
| `Open`, `Prepare`, `Step`, `Bind`, `Decode` | 500, detail logged not sent |

Modelled on the same seam a mature framework needs for cache, auth, and mail
drivers; each gets a mapper here rather than an import in `web`.
