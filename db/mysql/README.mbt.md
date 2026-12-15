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
This driver therefore uses `mysql_real_query` and escapes every value with
`mysql_real_escape_string`, which is the documented safe path for the text
protocol.

**This is client-side quoting, not server-side binding.** `interpolate` substitutes
each `?` with an escaped, quoted value, including a `?` inside SQL quotes or
comments. The helper does not parse SQL. Use a placeholder for a value that
contains a literal question mark rather than putting it inside the template.
The number of placeholders must match the number of parameters.

## Results

`query` returns positional rows (`Array[Array[String?]]`) with `None` for SQL
`NULL`. A caller that wants names selects them and reads by index.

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

- Values come back as text; type information is not read from the wire. Parse
  with the typed accessors (`as_int`, `as_bool`, ...) when the column type is
  known.
- **Binary columns cannot be read through this driver.** The text protocol has
  no lossless binary representation, so a column whose bytes are not valid
  UTF-8 raises `MysqlError::Decode(column~)` rather than silently replacing the
  bytes with U+FFFD. To read binary data, cast it to hex in the query
  (`SELECT HEX(blob_col)`) and decode the hex on the client, or use a driver
  with the binary protocol.
- `NO_BACKSLASH_ESCAPES` changes what `mysql_real_escape_string` produces. Do
  not enable it on the session used by this driver; the server's default mode
  is expected.
- No connection pool and no transactions helper in this package; use
  `execute("START TRANSACTION")` / `execute("COMMIT")` explicitly, or prefer
  `db/postgres` for new networked deployments.
