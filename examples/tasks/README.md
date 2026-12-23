# Tasks API

A small native MoonBit backend using only public Shanhai packages and the
system SQLite library. You need the stable MoonBit toolchain, a C compiler
and `libsqlite3`. No database server or Mooncakes download is required.

Existing projects generated before the 0.4 module rename can follow the
[manual migration and local rehearsal](../../docs/DEVELOPMENT-LOOP.md#move-an-existing-generated-tasks-project-to-04).
Fresh projects use the new module identity automatically.

## Foreground edit and rebuild

For a project scaffolded with `shanhai.py new`, copy the final `dev` command
printed by the generator. Both paths are quoted and absolute, so you can run
it from any directory. Change the suggested port if needed. It runs on IPv4
loopback with disposable private SQLite state. Bad builds keep the previous
worker serving; successful builds restart it. Run `python3 examples/tasks/verify_dev.py`
from the checkout to reproduce both paths with an independent HTTP client.
The check reads the same SQLite task using the original disposable token
after a failed rebuild and after a successful worker restart. Stopping
`dev` ends that session. The check also starts a fresh one on the same port
and verifies that it uses a new disposable token and an empty task list.
If you rename the generated directory within its existing parent, pass the
new directory path to `dev` and leave the module name in `moon.mod` intact.
When only the paired checkout release changes, restart `dev`: it updates
the dependency version in its private staged manifest, not the original
generated project. Reproduce that workflow with
`python3 -B examples/tasks/verify_dev_upgrade.py`. This is not a starter
migration or dependency upgrade command.
The generated package may add the exact lines `"lztxwd6666/shanhai-web/sse",` and
`"lztxwd6666/shanhai-web/template",` between the server and validation imports,
either independently or together in that order. Run
`python3 -B examples/tasks/verify_dev.py --combined-imports-only` to verify
escaped HTML and a finite SSE response after reload with the same row and
token. `--template-import-only` still checks template alone.
Other package configuration edits remain outside the constrained dev runner,
except for the domain package described below.

For a fixed app-owned `domain/` package, use `dev --with-domain` with
the canonical manifest and import described in
[Development loop](../../docs/DEVELOPMENT-LOOP.md#run-the-foreground-tasks-development-loop).
Run `python3 -B examples/tasks/verify_dev_domain.py` to verify a domain-only
save changes new task behavior while preserving the old row and token.

Use `python3 -B examples/tasks/verify_dev.py --diagnostic-path-only` to
verify that a normal compiler type error identifies the original source
file and line even when dev is launched elsewhere, then fixes and reloads
the app without losing the current row or token.

Use `python3 -B examples/tasks/verify_dev.py --ready-worker-stop-only` to
verify a stopped ready worker leaves its supervisor idle until the next save,
then recovers the same disposable database and token.

Use `python3 -B examples/tasks/verify_dev.py --reformat-workspace` to verify
that both `tasks-check` and `dev` accept whitespace-only formatting of
`moon.work` without changing either generated member or rewriting the source.

Use `python3 examples/tasks/verify_dev.py --rename-project` to verify that
layout, including reload and cleanup.


## Rehearse a STRICT model on a new copy

The original Tasks migration creates an ordinary SQLite table, while the
SQLite model generator deliberately requires `STRICT`. Do not edit the
existing version-1 migration. To see how to retain its ledger and generate a
typed model, run this **disposable fixture** from the checkout:

```sh
python3 -B examples/tasks/verify_strict_copy.py
```

The fixture generates and starts the unmodified app, creates tasks over
loopback, completes one and deletes the higher ID. It closes the service,
uses SQLite backup to make a rollback-journal snapshot, then reviews and
applies the [fixture-specific version-2 migration](strict_copy.sql) to a
new file only. The new table retains the task IDs, Boolean check and
AUTOINCREMENT high-water mark. The original schema and ledger remain
untouched.

It exports `TaskRow` from the STRICT copy with `generate --output` and checks
freshness. The disposable app is adapted to retain both migration versions
and use the generated schema and decoder, explicitly translating storage
`Int64` ID and 0/1 values into the original string ID and Boolean HTTP fields.
A second owned HTTP server reads the retained task and creates a new task
without reusing the deleted ID. Python SQLite independently verifies the
STRICT flag, rows and both checksums, and a final snapshot passes model
freshness.

The migration SQL is for the untouched **starter v1 schema only**, with no
extra indexes, triggers, incoming foreign keys, or additional columns. It
rebuilds the table on a disposable copy; it is not an automatic upgrade,
generic migration plan or in-place production workflow.

## Start

From a **generated project**, run:

```sh
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native
```

From the **framework checkout**, create that project first:

```sh
python3 scripts/shanhai.py new ../my-api
cd ../my-api
```

The generator prepares files privately before creating the destination and
refuses to overwrite existing paths. If it reports that no project files were
published, fix the preparation error and retry the same destination. It writes
a relative `moon.work` reference to the checkout and a random development
token in `.local-token` (owner-only, ignored by Git). Keep both directories
together, or update the workspace path after moving either. Limit commands
such as `moon fmt cmd/main` to your own package; the workspace includes Shanhai.

## Check environment configuration

In a generated project, the same environment parser used by normal startup
can run without opening the database or binding a listener:

```sh
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native -- --check-config
```

A packaged binary accepts `--check-config` directly with the intended
service environment. The check validates the token format and nonempty database
path, and applies the framework's environment parser and range checks. It
does not check database permissions, run migrations, or test the listener address.
It exits nonzero on invalid settings or an unknown command-line flag.

## Check the SQLite runtime

On the Linux machine that will run a built Tasks binary, check its SQLite
adapter before provisioning any service credentials:

```sh
/path/to/main.exe --check-sqlite
```

The binary opens an in-memory SQLite connection, runs `SELECT 1`, and exits
nonzero if either step fails. It does not read `TASKS_TOKEN`, open `TASKS_DB`,
or bind a listener. Unlike `--check-config`, this verifies that the running
artifact can use `libsqlite3`, but not that it can write the deployed state
volume, run your migrations, or become ready to serve.

## Check an existing Tasks database before startup

For an already initialized, trusted offline database or consistent snapshot,
use the packaged binary's read-only probe:

```sh
TASKS_DB=/path/to/closed-tasks-copy.sqlite3 /path/to/main.exe --check-existing-db
```

The explicit `TASKS_DB` is required. This checks the same table projection
as `/readyz` using a read-only connection and a short busy timeout. It
does not require or read `TASKS_TOKEN`, migrate the database, create a
new database, or bind a listener. Success establishes that the Tasks read
query works, not that writes, migration checksums, row types, or integrity
will pass on startup. SQLite read-only opens can interact with WAL sidecars;
prefer a closed rollback-journal snapshot for a nonmutating offline check.
The probe is not part of the default deployment launcher or a substitute
for the live readiness endpoint.

Run `python3 -B examples/tasks/verify_existing_db.py` from the checkout to
build a generated app, create a real task, verify `/readyz`, then check a closed
disposable snapshot with no credentials and a reserved loopback port.
Independent SQLite readback confirms the original row and unchanged file
bytes for that snapshot.

## Try the API

In a second terminal, use the port of your running service. For the manual
start above, use `.local-token` from the generated project directory. For
`shanhai.py dev`, set `token_file` to the exact disposable token file path
printed by that command instead. The dev service does not use `.local-token`.

```sh
base=http://127.0.0.1:8080
token_file=.local-token
auth="Authorization: Bearer $(cat -- "$token_file")"
curl -i "$base/readyz"
curl -i -H "$auth" -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":false}' "$base/api/tasks"
curl -i -H "$auth" "$base/api/tasks?done=false&limit=20&offset=0"
```

Use the path from the POST response's `Location` header (on a fresh database,
`/api/tasks/1`) to retrieve, replace, update completion or delete a task:

```sh
task="$base/api/tasks/1"
curl -i -H "$auth" "$task"
curl -i -X PUT -H "$auth" -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":true}' "$task"
curl -i -X PATCH -H "$auth" -H 'Content-Type: application/json' \
  -d '{"done":false}' "$task"
curl -i -X DELETE -H "$auth" "$task"
```

- `GET /livez` reports liveness. `GET /readyz` reads the tasks table; a
  failed read returns 503. Both are public.
- Task endpoints require the token. POST returns 201; PUT, PATCH and DELETE return
  204, missing tasks return 404. IDs are decimal strings. Lists are ordered
  by ID with a default limit of 20, maximum 100 and nonnegative offset.
  Use a single `done=true` or `done=false` to filter; omit it to list both.
  The offset starts within the filtered list. For example,
  `done=false&limit=1&offset=1` returns the second pending task by ID.
  Alternatively pass `after_id` as a positive decimal Int64 task ID to
  continue strictly after that ID with the same filter and limit; do not
  supply `offset` with it. This avoids skipping later tasks when earlier
  tasks leave the filter, but is not a database snapshot.
- PATCH changes only completion and accepts a JSON object containing only a
  boolean `done`. It leaves the existing title unchanged. Resending the same
  completion value still returns 204. PUT still replaces both fields.
- POST, PUT and PATCH take at most 4 KiB of JSON (413 on overflow). Wrong media
  type is 415; malformed JSON, missing fields or incorrect types are 400.
  Leading and trailing Unicode whitespace is trimmed. A title outside
  1–200 Unicode scalar values after trimming returns 422 with
  `errors[0].path` set to `/title`. Framework errors can be plain text.

From the checkout, `python3 -B scripts/load/tasks_smoke.py --probe-logs-only` verifies that each public health response is marked `Cache-Control: no-store` and that its request ID matches one JSON access record.

From the framework checkout, run `python3 -B scripts/load/tasks_smoke.py`
to build a fresh downstream starter and verify filtering before pagination
over HTTP against its disposable SQLite database.

## Change and deploy

- `main.mbt` reads settings and owns the connection. `store.mbt` defines
  the records, typed table and migration. Append new migrations rather
  than editing applied SQL. `routes.mbt` wires handlers, auth and JSON logs.
  The application middleware adds a request id; responses rejected at the
  wire layer before dispatch can omit it. Tests inject an in-memory database;
  no port or token is needed for them.
- Use `SHANHAI_HOST` and `SHANHAI_PORT` to change the loopback default.
  Set `TASKS_DB` to a durable path (default `tasks.sqlite3` in the process's
  working directory). Back up this file. SQLite calls are synchronous;
  this is a single-service starter, not a high-concurrency database design.
- Build with `moon build cmd/main --target native --release`. Run the executable
  printed by Moon with a fresh `TASKS_TOKEN` (32 random bytes encoded as 64
  hex characters) from your deployment's secret store. Never deploy the
  development token. A shared bearer token is not per-user authorization.
  Terminate TLS in front of the listener before exposing it outside loopback.
- Invalid settings, failed migrations and bind errors exit nonzero. On Unix,
  send SIGTERM to the executable and allow more than
  `SHANHAI_SHUTDOWN_TIMEOUT_MS` (default 30000) before forcing termination.

Run `python3 -B examples/tasks/verify_dev.py --done-patch-only` from the
framework checkout to verify that a generated app preserves a newer title
across repeated completion updates on an owned loopback listener.

Run `python3 -B examples/tasks/verify_dev.py --cursor-pages-only` to verify
keyset pagination across a normal completion update on the generated app.
