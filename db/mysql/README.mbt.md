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

**Parameters are always bound, never interpolated.** `interpolate` substitutes
each `?` with an escaped, quoted value; a template with a different number of
placeholders than parameters is an error, not a best guess.

## Results

`query` returns positional rows (`Array[Array[String?]]`) with `None` for SQL
`NULL`. A caller that wants names selects them and reads by index.
