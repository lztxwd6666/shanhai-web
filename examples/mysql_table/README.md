# Typed MySQL table CRUD and transactions

This local-only example uses `@mysql.Table` for typed CRUD, explicit
`Conn::transaction` commit and rollback, and an independent raw SQL readback.
The table is temporary (`CREATE TEMPORARY TABLE`), so it disappears when the
connection closes; use a disposable local database.

Set `SHANHAI_MYSQL_USER` and `SHANHAI_MYSQL_DATABASE`; set
`SHANHAI_MYSQL_PORT` if the server is not on 3306, and
`SHANHAI_MYSQL_PASSWORD` in the shell if the fixture account needs one. The
example connects only to loopback.

```sh
moon run examples/mysql_table --target native
```

Expected output:

```text
typed CRUD ok; transaction commit kept 1 row; rollback discarded 1 row
independent SQL readback: first=updated, committed=NULL
```

The example exercises `insert_get`, `find`, `update`, `transaction` commit and
callback-error rollback, raw `query` readback, `count`, and `delete`. Values
use typed parameter encoding (`interpolate_values`), including raw `BLOB`
bytes and SQL `NULL`; this is client-side typed quoting on the text protocol,
not server-side prepared binding. `insert_get` uses `RETURNING` (MariaDB
10.5+); on Oracle MySQL 8 use `insert` plus `find` instead.
