# Isolate a blocking SQLite write from the HTTP event loop

`POST /reserve/{units}` reserves 1–100 stock units. The Linux app starts a
copy of its own executable for that transaction. Only the child opens the
SQLite connection; the HTTP process can still answer other requests while
the child waits on a writer lock.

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

Use the printed loopback address in another terminal, for example
`curl -i -X POST "http://$address/reserve/2"` after setting `address`.
With the initial stock of three, the first request returns **200 reserved**
and commits its receipt; the second returns **409 declined** and rolls the
staged receipt back. Stop the app with Ctrl-C. This example does not
migrate existing databases or accept client-supplied database paths.

## Execution and cancellation

- One active worker per server process, no wait queue. A second reservation
  gets **503 busy** immediately, and `GET /availability` still responds.
- No shell or inherited environment. The child runs `/proc/self/exe` with a
  fixed operation, a startup-owned database path and the canonical quantity.
  SQL values are bound. No connection, callback, SQL or credential is passed
  in the arguments or environment. This is not a security sandbox. Results use fixed exit codes, not collected output.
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
