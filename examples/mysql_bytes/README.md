# Read MySQL byte values without text decoding

Use a **disposable local** MySQL/MariaDB database and a test account that can
create temporary tables. The example connects only to `127.0.0.1`.

Set `SHANHAI_MYSQL_USER` and `SHANHAI_MYSQL_DATABASE`; set
`SHANHAI_MYSQL_PORT` if the server isn't on 3306. If the test account has a
password, provide it via `SHANHAI_MYSQL_PASSWORD`, not in source control.

```sh
moon run examples/mysql_bytes --target native
```

Expected output:

```text
nonempty: 00ff41 (3 bytes)
empty: 0 bytes
missing: SQL NULL
```

The temporary table disappears on close. The example uses the text protocol:
`UNHEX(?)` receives a quoted hex string; only the **read** preserves raw bytes.
It does not demonstrate server-side parameter binding or a typed CRUD layer.
Verified with MariaDB 11.8.9 and Connector/C 3.4.10, not Oracle MySQL.
