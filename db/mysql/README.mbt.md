# shanhai/db/mysql

A MySQL / MariaDB client.

`libmariadb` is resolved with `dlopen` at first use: no headers at build time and
no `-lmariadb` at link time.

```moonbit nocheck
let conn = Conn::open(user="app", password="...", database="app")
let _ = conn.execute("INSERT INTO notes (body) VALUES (?)", ["hi 'there'"])
let rows = conn.query("SELECT body FROM notes WHERE body = ?", ["hi 'there'"])
conn.close()
```

## Why the text protocol

The prepared-statement protocol needs a byte-exact `MYSQL_BIND` struct whose
layout differs between client library versions; guessing it corrupts the stack.
This driver therefore uses `mysql_real_query` and escapes each string value
with `mysql_real_escape_string`. A client escape error or invalid reported
length raises `MysqlError::Encode` before the query is sent. Use `quote` only
for string values, never table or column names.

**This is client-side quoting, not server-side binding.** `interpolate` substitutes
each `?` with an escaped, quoted value, including a `?` inside SQL quotes or
comments. The helper does not parse SQL. Use a placeholder for a value that
contains a literal question mark rather than putting it inside the template.
The number of placeholders must match the number of parameters.

## Results

`query` returns the first result as positional rows
(`Array[Array[String?]]`), or an empty array if the first result has no row
set. SQL `NULL` is `None`; select fields in a known order and read by
index. `execute` returns the affected-row count from the first result
(zero if it returns a row set).

Use `execute_with_insert_id` when you also need the connector's insert ID
from the same execution. It returns `(affected, UInt64?)`: a connector
ID of zero becomes `None`, and a row set returns `(0L, None)`. The ID
is whatever Connector/C reports for the first result, not a promise that
the statement generated an AUTO_INCREMENT value. Later results are drained
before returning; later IDs are not returned, and an error in a later
result still raises. This helper was verified on MariaDB, not Oracle MySQL.

Use `query_map(sql, params, decode~)` to convert positional rows to your
own application type. The driver drains all results before running the
decoder in row order. Empty results call no decoder; the first decoder
error propagates unchanged instead of yielding a partial result. A decoder
can distinguish SQL NULL (`None`) from empty text (`Some("")`). This is a
mapper over the existing text rows, not named-column metadata or a typed
table layer. The mapper's live test was verified on MariaDB, not Oracle MySQL.

Use `query_bytes(sql, params)` for binary columns or other results that
should not be decoded as UTF-8. Cells are owned bytes in result order;
SQL NULL is `None`, distinct from `Some(b"")`. For example:

```moonbit nocheck
let rows = conn.query_bytes("SELECT UNHEX(?), NULL", ["00ff41"])
assert_eq(rows, [[Some(b"\x00\xffA"), None]])
```

This changes result decoding only. Parameters are still quoted strings
on the text protocol, not server-side binds or binary write parameters. See the
[local binary result example](../../examples/mysql_bytes/README.md).

For a stored routine that returns several results, both methods consume
the remaining results before returning. Neither method exposes later row
sets. A server error in a later result still raises `MysqlError::Query`.
An ordinary SQL error does not by itself close the connection. A failed
result read or a connector error such as a lost or out-of-sync
connection does close it.

`mysql_fetch_lengths` reports 0 for both NULL and an empty string, so the
adapter checks the row cell's pointer: NULL is `None`, `''` is `Some("")`.
A result set that fails mid-stream (connection lost, out of memory) raises a
query error instead of looking like a short result; `mysql_field_count`
distinguishes "no result set" from a failed `mysql_store_result`.

## Timeouts

`Conn::open` sets `MYSQL_OPT_CONNECT_TIMEOUT`, `MYSQL_OPT_READ_TIMEOUT`, and
`MYSQL_OPT_WRITE_TIMEOUT`, all defaulting to 5 s. Public options use positive
milliseconds; Connector/C uses whole seconds. The driver rounds up (for
example, `read_timeout_ms=1501` requests 2 seconds). These are client network
timeouts, not a hard end-to-end query deadline. For longer reads, increase
`read_timeout_ms` explicitly.

## Runtime model

This driver is **synchronous**: every call blocks the calling thread in
`libmariadb`, and there is no pool or async wrapper in this package. It must
not be used on a high-concurrency request path — a slow server stalls the
worker, not just the request. Use `db/postgres` (async) for request paths.

## Live tests

The default local server at `127.0.0.1:3306` is optional. Setting any nonempty
`SHANHAI_MYSQL_HOST`, `_PORT`, `_USER`, `_PASSWORD` or `_DATABASE` (same prefix)
requires the integration suite to connect. Use a dedicated test database
where the account can create temporary tables. Fixtures are connection-local.

## Limitations

- This adapter returns UTF-8 strings, not typed values or raw bytes. It
  raises `MysqlError::Decode(column~)` on invalid UTF-8. To read arbitrary
  bytes, select `HEX(blob_col)` and decode the hex on the client.
- `NO_BACKSLASH_ESCAPES` is unsupported. Depending on the client library,
  `mysql_real_escape_string` may reject the operation in this mode.
- No connection pool and no transactions helper in this package; use
  `execute("START TRANSACTION")` / `execute("COMMIT")` explicitly, or prefer
  `db/postgres` for new networked deployments.

For buffered HTTP writes, `@integrations.mysql_transaction_handler` uses
the same checked transaction result and takes an explicit commit or rollback
decision rather than inferring it from the response status. See
[the transaction integrations](../../integrations/README.mbt.md).
