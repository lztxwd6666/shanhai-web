# MySQL request transactions

This local-only example writes through one borrowed MySQL connection per
request. Both routes return HTTP 200, but only the explicitly committed
transaction persists. No tables are created or removed by the application.

Use a fresh, disposable MariaDB database. With its database client, create an
empty transactional table in that database:

```sql
CREATE TABLE shanhai_demo_outcomes (label VARCHAR(32) PRIMARY KEY) ENGINE=InnoDB;
```

Set `SHANHAI_MYSQL_USER` and `SHANHAI_MYSQL_DATABASE` to the local fixture
account and database. If needed set `SHANHAI_MYSQL_PASSWORD` in your shell
without putting it in source control, and `SHANHAI_MYSQL_PORT` (default 3306).
Set `SHANHAI_PORT` to change the HTTP port (default 8080). Both the database
and HTTP server are fixed to loopback.

```sh
moon run examples/mysql_transaction --target native
```

From another shell, send each POST once, adjusting the port if configured:

```sh
curl -i -X POST http://127.0.0.1:8080/save
curl -i -X POST http://127.0.0.1:8080/decline
```

Expected body: `saved` and `declined`, respectively. Independently verify
persistence from the database client:

```sql
SELECT label FROM shanhai_demo_outcomes ORDER BY label;
```

Only `saved` should appear. Stop the demo when finished; use a fresh fixture to
repeat it.

Verified with MariaDB 11.8.9 and Connector/C 3.4.10. This demonstrates explicit
transaction decisions, not a production service, a typed CRUD layer, or
server-side parameter binding. Connector calls are synchronous; values use the
driver's existing quoted text SQL path.
