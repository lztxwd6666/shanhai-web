# One SQLite transaction per inventory request

From the checkout with MoonBit, SQLite and Python 3 installed, run:

```sh
python3 -B examples/sqlite_unit_of_work/verify.py
```

The verifier creates a disposable SQLite file and launches a finite
loopback-only HTTP app. Each `POST /reserve` stages a receipt on its borrowed
connection, then tries to reserve two units. The guarded update makes the
first request commit and the second return an explicit business rollback.
Both responses are HTTP 200 and fully buffered; HTTP status does not decide
whether to commit. An independent SQLite reader verifies one receipt and
one unit remaining after the app exits. The accepted reservation also
stages an optional bonus in a nested SQLite savepoint. Its business
rollback leaves no bonus while preserving the outer receipt.

For illustration only, `GET /pool` reports `live/idle`: `0/0` before the first
request, `1/0` inside either transaction and `1/1` afterward. The synchronous
pool counts open and idle connections, not waiting work or cancellation.
Do not add a public pool endpoint to an application just to copy this
fixture. It requires no external service and does not operate on existing
databases.
