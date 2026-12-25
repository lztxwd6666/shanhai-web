# Isolate a blocking SQLite write from the HTTP event loop

`POST /reserve/{units}` reserves 1–100 stock units. The Linux app starts a
copy of its own executable for that transaction. Only the child opens the
SQLite connection; the HTTP process can still answer other requests while
the child waits on a writer lock. Use the keyed route below when a caller
needs to recover a lost acknowledgement.

From the checkout, with native MoonBit, system SQLite, Python 3 and procps `ps`:

```sh
python3 -B examples/sqlite_isolated_write/verify.py
```

The verifier creates its own database and calls the real HTTP routes. To
run the same app interactively on a **fresh disposable file**, with the
SQLite CLI available:

```sh
dir=$(mktemp -d)
sqlite3 "$dir/stock.sqlite" < examples/sqlite_isolated_write/schema.sql
moon run examples/sqlite_isolated_write --target native -- "$dir/stock.sqlite"
```

Before binding, the app launches a bounded read-only startup child to check
the existing file's WAL mode, stock row and receipt projection. A missing,
incomplete or non-WAL database is refused without creating a database or
starting a listener. This is not a general schema validator or migration
runner; use the initialized disposable file above and keep it stable.

Use the printed loopback address in another terminal, for example
`curl -i -X POST "http://$address/reserve/2"` after setting `address`.
With the initial stock of three, the first request returns **200 reserved**
and commits its receipt; the second returns **409 declined** and rolls the
staged receipt back. Stop the app with Ctrl-C. This example does not
migrate existing databases or accept client-supplied database paths.

## Reconcile a reservation without sending the command again

Choose a case-sensitive, non-secret business ID (1–64 ASCII letters, digits,
hyphens or underscores) **before** sending the command. On a fresh example database:

```sh
curl -i -X POST "http://$address/reservations/order-42/2"  # 200 reserved order-42 2
curl -i "http://$address/reservations/order-42"            # 200 reserved order-42 2
```

If the write response is lost, use the **GET**, including after restarting
the app on the same database. It opens a read-only connection in a child;
it does not issue a second reservation. **404 no committed receipt** means
none was visible to *this read*, not that an in-flight write cannot commit.
Receipt lookups are not cached. While the write slot is busy, a separate
read-only worker can still see committed receipts. GET does not wait for an
in-flight write to settle. A busy **read** slot returns 503; it is not a miss.

The successful receipt and debit are one transaction. SQLite serializes
the ID lookup and debit; a unique column protects the business ID across
server processes. An explicit second POST with the same ID and quantity
returns the same receipt without another debit. A different quantity on
the same committed ID returns **409 reservation ID conflict**. Insufficient
stock returns **409 declined** and leaves no receipt. The unkeyed
`/reserve/{units}` route still treats every POST as a new command.

The ID is global to this disposable application, not a credential. There
is no user scoping, deletion/expiry, automatic replay, general HTTP
idempotency, or exactly-once delivery guarantee. The verifier discards a
command response, restarts the app, reads by ID, and exercises a duplicate
business ID through two server processes against the same SQLite file.

## Execution and cancellation

- At most one write and one read worker per server process (two children
  total), no wait queues. A second operation **of the same kind** gets
  **503 busy** immediately. `GET /availability` still responds and reports
  `busy` while either slot is occupied. Reads use the WAL database prepared
  by `schema.sql`; this does not eliminate filesystem or SQLite lock waits.
  Availability reports worker admission state, not continuous database health.
- No shell or inherited environment. The child runs `/proc/self/exe` with a
  fixed operation, a startup-owned database path, and checked ID/quantity
  arguments. SQL values are bound. No connection, callback, SQL or credential
  crosses the boundary. This is not a security sandbox. Workers return fixed
  status codes; only a successful receipt lookup emits output (the checked
  quantity, one to three ASCII digits).
- A four-second deadline cancels and reaps the worker before releasing the
  slot. The app never retries the action. A **504 outcome unknown** is not
  evidence of rollback: cancellation could race with a successful commit.
  A lost acknowledgement must be reconciled before a business-level retry.
  The verifier deliberately holds the writer lock until after the 504, so
  in *that case* no transaction could start. It checks that the child is
  gone, reuses the slot, and independently reads stock and receipts.
- This is an application-owned SQLite isolation pattern, **not** an async
  driver, a persistent worker pool, a MySQL adapter or a throughput claim.
  Process startup costs time; SQLite still has one writer per database.
  An HTTP client disconnect is not promised to cancel an admitted write.
