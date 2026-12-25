# Tasks API

Build a small JSON backend with SQLite and Shanhai's public MoonBit packages.
Use a Linux machine with Python 3, the stable MoonBit toolchain, a C compiler
and the system `libsqlite3`; the request examples use `curl`. No database
server or Mooncakes download is required.

## Start

From the **framework checkout**, create the starter in a new sibling directory:

```sh
python3 scripts/shanhai.py new ../my-api
cd ../my-api
```

Already generated the project? Start here, in the **generated project directory**:

```sh
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native
```

Leave this terminal running. The default address is `http://127.0.0.1:8080`.
Open another terminal in the generated directory to [try the API](#try-the-api).

The generator prepares files privately and refuses to overwrite an existing
destination. If it reports that no files were published, fix the preparation
error and retry. The relative `moon.work` points to the checkout; keep the
directories together or update that path after moving either. Limit commands
such as `moon fmt cmd/main` to your own package. `.local-token` contains a
random development token and is owner-only and ignored by Git.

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
task=$(curl -fsS -H "$auth" -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":false}' "$base/api/tasks" |
  python3 -c 'import json, sys; print(sys.argv[1] + json.load(sys.stdin)["id"])' "$base/api/tasks/")
printf 'Created: %s\n' "$task"
curl -i -H "$auth" "$base/api/tasks?done=false&limit=20&offset=0"
```

The readiness probe returns `200` with `ready`. A successful POST returns
`201` and a `Location`; the filtered list returns `200`.

The POST above saves the new task's URL in `task` using the ID in its JSON
response. In the **same terminal**, use that URL to retrieve, replace, update,
and finally delete only that task, even if your database already has other rows:

```sh
curl -i -H "$auth" "${task:?Create a task first}"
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

## Foreground edit and rebuild

For an edit-and-restart loop, stop the manual server if it is using the same
port, then run the `dev` command printed by the generator. Its paths are
absolute, so you can run it from any directory. A failed build keeps the old
worker serving; a successful one starts a new worker. This is a rebuild and
restart, not in-process hot reload.

`dev` uses a loopback port, a private database and a disposable token. Data
and the token survive worker restarts **within** the session, not a fresh
`dev` invocation. Use the token path printed by `dev`, not `.local-token`.
See the [Tasks watcher](../../docs/DEVELOPMENT-LOOP.md#tasks-watcher) for
supported inputs and the [verification recipes](VERIFICATION.md#foreground-edit-and-rebuild)
for import changes, app-owned packages and compiler diagnostics.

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

Existing projects generated before the 0.4 module rename can follow the
[manual migration and local rehearsal](../../docs/DEVELOPMENT-LOOP.md#move-an-existing-generated-tasks-project-to-04).
Fresh projects use the new module identity automatically.

## Check environment configuration

In a generated project, the same environment parser used by normal startup
can run without opening the database or binding a listener:

```sh
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native -- --check-config
```

A packaged binary accepts `--check-config` directly with the intended
service environment. The check validates the token format and nonempty database
path, and checks the effective TCP address and limits before startup would
open SQLite. Use a numeric address such as `127.0.0.1` or `[::1]`, not
`localhost`. The check does not bind the port, check database permissions, or
run migrations; an occupied port still passes preflight.
It exits nonzero on invalid settings or an unknown command-line flag.

For a nonsecret listener profile, pass `--config ./listener.json` while
serving, or `--check-config --config ./listener.json` for the same preflight.
For example, `{"port":8087}` selects the listener port, unless overridden by
`SHANHAI_PORT`. See [supported fields and limits](../hello/configured/README.md).
The regular file must be operator-controlled and at most 8192 bytes; it is
never auto-discovered. The Task token and SQLite path still come from the
service environment. The packaged credential/state launcher forwards the same
explicit arguments; see the [systemd](../../docs/DEPLOY-LINUX.md#start-and-verify)
and [container](../../docs/DEPLOY-CONTAINER.md#mount-state-and-the-credential)
examples. The `dev` supervisor uses its own separate settings.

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

The [offline probe fixture](VERIFICATION.md#existing-database-probe) shows how
to rehearse this against a disposable closed snapshot.

## Rehearse a STRICT model on a new copy

Code generation requires a `STRICT` table; the starter's v1 table is not
`STRICT`. Do not edit its applied migration. The [copy rehearsal](VERIFICATION.md#rehearse-a-strict-model-on-a-new-copy)
runs a fixture-specific v2 migration on a **new disposable database only**;
it is not a generic migration or an in-place upgrade.
