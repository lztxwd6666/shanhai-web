# Verify the Tasks starter

These optional maintainer checks are not required to run the app. For a first
request, follow [Start and Try the API](README.md#start). Run the fixture
commands below from the **framework checkout**, not the generated project.

## HTTP routes and health probes

From the checkout, `python3 -B scripts/load/tasks_smoke.py --probe-logs-only` verifies that each public health response is marked `Cache-Control: no-store` and that its request ID matches one JSON access record.

From the framework checkout, run `python3 -B scripts/load/tasks_smoke.py`
to build a fresh downstream starter and verify filtering before pagination
over HTTP against its disposable SQLite database.

Run `python3 -B examples/tasks/verify_dev.py --done-patch-only` from the
framework checkout to verify that a generated app preserves a newer title
across repeated completion updates on an owned loopback listener.

Run `python3 -B examples/tasks/verify_dev.py --cursor-pages-only` to verify
keyset pagination across a normal completion update on the generated app.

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
[Development loop](../../docs/DEVELOPMENT-LOOP.md#tasks-watcher).
Run `python3 -B examples/tasks/verify_dev_domain.py` to verify a domain-only
save changes new task behavior while preserving the old row and token.

Use `python3 -B examples/tasks/verify_dev.py --diagnostic-path-only` to
verify that a normal compiler type error identifies the original source
file and line even when dev is launched elsewhere, then fixes and reloads
the app without losing the current row or token.

Use `python3 -B examples/tasks/verify_dev_profile_reload.py` to read
effective dev listener limits over HTTP before and after a same-port restart
and confirm the original authenticated row, one native build, and the same
worker after invalid limit or port changes.

Use `python3 -B examples/tasks/verify_dev.py --ready-worker-stop-only` to
verify a stopped ready worker leaves its supervisor idle until the next save,
then recovers the same disposable database and token.

Use `python3 -B examples/tasks/verify_dev.py --reformat-workspace` to verify
that both `tasks-check` and `dev` accept whitespace-only formatting of
`moon.work` without changing either generated member or rewriting the source.

Use `python3 examples/tasks/verify_dev.py --rename-project` to verify that
layout, including reload and cleanup.

## Existing database probe

Run `python3 -B examples/tasks/verify_existing_db.py` from the checkout to
build a generated app, create a real task, verify `/readyz`, then check a closed
disposable snapshot with no credentials and a reserved loopback port.
Independent SQLite readback confirms the original row and unchanged file
bytes for that snapshot.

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
