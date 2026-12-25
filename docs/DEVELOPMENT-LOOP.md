# Inspect local development inputs

On Linux, use Python to inspect the files a development reloader would track.
Run this from the framework checkout with the path to your application's
module directory (the directory containing `moon.mod`):

```sh
python3 scripts/dev_inputs.py ../my-service
```

The command prints one sorted JSON snapshot, then exits. It reports relative
paths and filesystem metadata, not file contents. Compare two snapshots to
see changes in the set of inputs or their metadata. File replacement is visible
even if the replacement has the same size and modification time.

- Inputs are MoonBit source, C source and headers, and `moon.mod`, `moon.pkg`,
  and `moon.work`. Tests and Markdown are not rebuild inputs by default.
  If a scanned package has only a regular legacy `moon.pkg.json`, the check
  stops and asks for `moon.pkg`, the format used by the current toolchain.
  A stale JSON file beside a regular `moon.pkg` is not tracked; Moon may
  still warn about it. This check does not migrate or validate package contents.
- Hidden paths, build/cache directories, symlinks, special files, and nested
  modules are skipped. `moon.work` itself is tracked, but referenced workspace
  members (such as a sibling Shanhai checkout) are not scanned.
- The scan stops with an error, without printing a partial list, after 20,000
  directory entries or if a source directory is more than 32 levels deep.
  The root `moon.mod` must remain present long enough to be included. Files may
  change during a scan, so the result is not an atomic filesystem snapshot.
  Retry a scan that fails while files are being edited.
- Capture uses indented JSON when it fits the baseline reader's 16 MiB limit.
  It falls back to compact JSON without changing the fields, or fails without
  emitting a snapshot if even compact JSON exceeds the limit.

## Plan a rebuild without running one

Save a baseline for the same application, for example after a successful
manual build, then compare it after editing:

```sh
SNAPSHOT=$(mktemp)
python3 scripts/dev_inputs.py ../my-service > "$SNAPSHOT"
# Edit the application before planning.
python3 scripts/dev_inputs.py ../my-service --plan-against "$SNAPSHOT"
```

Keep this build-only snapshot for the shell and Tasks examples below. Run
those examples in the same shell, or set `SNAPSHOT` to the same file again
in a new shell.

The result is JSON with a `rebuild` boolean and sorted `added`, `changed`, and
`removed` paths. A successful comparison exits zero regardless of whether
inputs changed. A malformed or unreadable baseline is an error; save a new
snapshot instead. Save and compare snapshots for the same module on the same
machine. The baseline must be a regular file (not a symlink or pipe), at most
16 MiB, with no more than 20,000 input records.

The plan tracks metadata changes only. It does not inspect an executable,
determine whether a deployment is current, run Moon, or update the baseline.

### Use the plan in a shell

With `--plan-against`, opt in to `--exit-code-on-change` for a distinct status:

| Exit status | Meaning |
|---|---|
| `0` | The comparison succeeded and tracked inputs are unchanged. |
| `3` | The comparison succeeded and tracked inputs changed. |
| `1` | The scan or baseline failed; there is no valid plan. |
| `2` | The command-line arguments were invalid. |

The tool still prints the same JSON on `0` or `3`. Without the new option,
both successful comparisons still exit `0`. Use the saved `SNAPSHOT` from
the previous section:

```sh
status=0
python3 scripts/dev_inputs.py ../my-service --plan-against "$SNAPSHOT" \
  --exit-code-on-change || status=$?
case "$status" in
  0) echo "No tracked module inputs changed" ;;
  3) echo "Tracked module inputs changed; a local check may be useful" ;;
  *) echo "Could not compare inputs" >&2; exit "$status" ;;
esac
```

This is a decision for the tracked module only. A change in a sibling
workspace member still needs its own check. The script does not start or
approve a build or a process.

## Look for test-only changes

When deciding whether an edit warrants running tests, capture and compare a
separate test-aware baseline. It includes the default inputs, MoonBit blackbox
and whitebox test files (`*_test.mbt`, `*_wbtest.mbt`), and `.mbt.md` files that
can contain doctests. The tool does not read their contents or track ordinary
Markdown.

```sh
TEST_SNAPSHOT=$(mktemp)
python3 scripts/shanhai.py inputs ../my-service --include-tests > "$TEST_SNAPSHOT"
# Edit the application or tests before planning.
python3 scripts/shanhai.py inputs ../my-service --include-tests --plan-against "$TEST_SNAPSHOT"
rm -- "$TEST_SNAPSHOT"
```

In this mode, `rebuild` and `--exit-code-on-change` refer to changes in the
expanded input set. A build-only snapshot cannot be compared as a test-aware
snapshot, or vice versa. This is a metadata check, not proof that tests still
pass: it does not track arbitrary fixture data, environment changes, or
unlisted workspace members, and it never runs tests.

## Check a generated Tasks workspace

Before building a generated Tasks project, check its entry package
and workspace link from the Shanhai checkout:

```sh
python3 scripts/check_tasks.py ../my-service
```

For a generated two-member `moon.work`, this checks that the second member
still names this checkout. If the app moved, the error shows the expected
relative member. It reports the number of tracked inputs and can include the
existing rebuild plan using the same build-only snapshot:

```sh
python3 scripts/check_tasks.py ../my-service --plan-against "$SNAPSHOT"
```

After your last comparison, run `rm -- "$SNAPSHOT"` to remove the temporary
file, even if you do not use the Tasks check.

The check is read-only. It does not run Moon, read the development token,
open SQLite, or follow paths named in `moon.work`. This is specific to the
starter's layout. Use `dev_inputs.py` directly for a custom layout.
The two generated members can use Moon's canonical multiline formatting
with a single trailing comma, as produced by `moon fmt`. Their values and
order must remain unchanged.

If you switch or update the linked checkout, compare the app's requested
Shanhai version to the checkout's declared version before building:

```sh
python3 scripts/shanhai.py tasks-check ../my-service --dependency-plan
```

The `dependency_plan` reports `declared_version`, `checkout_version`, and
`versions_match`. A mismatch is still a successful report: Moon can use the
workspace checkout instead of the requested version. If that is not what you
intended, select the matching checkout or change the app's requirement after
checking compatibility. A missing or repeated Shanhai import is an error.
The optional check reads at most 64 KiB from each `moon.mod` and expects the
starter's multiline `import { ... }` form. It does not resolve version ranges,
query a registry, inspect other dependencies, or verify build compatibility.

To preview the standard native check and test commands for a verified Tasks
workspace, without running them:

```sh
python3 scripts/shanhai.py tasks-check ../my-service --command-plan
```

The JSON adds a `command_plan` with a working directory and separate `check`
and `test` argument arrays. It only lists the generated `cmd/main` package.
Both commands use `--frozen`, which disables dependency sync; the check also
uses `--no-mbti` to avoid rewriting generated package interface files. The command
preview is independent of a saved input plan: tests and sibling workspace
sources are not tracked by that plan, so unchanged inputs don't imply a test
can be skipped. The preview does not run Moon. Only run the listed commands
yourself in a project you trust; `--frozen` is not a sandbox.

## One entry point for generation and checks

From the framework checkout, create a new sibling Tasks backend:

```sh
python3 scripts/shanhai.py new ../my-service
python3 scripts/shanhai.py tasks-check ../my-service --dependency-plan
```

`new` uses the same generator as `python3 scripts/new.py ../my-service`.
It writes only the new project and refuses to overwrite existing paths. It
prints a foreground `dev` command with both paths absolute and shell-quoted,
so you can copy that line from any directory, including paths with spaces.
Change its suggested port if 8080 is in use. The unified generator's printed
direct check, test and run commands and its generated READMEs use `--frozen`
to avoid dependency synchronization with a registry; the paired source
checkout supplies Shanhai. Scaffolding does not execute Moon or start the service.

On Linux, run `sh scripts/load/tasks_cli_new_smoke.sh .` from this checkout
to reproduce generation, verify overwrite refusal, and build and run the
generated starter against a temporary SQLite file. An independent HTTP
client checks one `GET /readyz` on the owned IPv4 loopback listener. The
fixture does not read or print the generated token or test graceful shutdown.

The existing `inputs`, `tasks-check`, `workspace-plan` and `version` commands
remain read-only. Run `python3 scripts/shanhai.py --help` to list all commands.

Use `python3 scripts/shanhai.py version` to print the local checkout's declared
module and version as JSON. This is the same metadata the Tasks generator uses
for its framework dependency. It reads the checkout's `moon.mod`, not the
installed toolchain, Git history, or the published registry.

## Move an existing generated Tasks project to 0.4

Shanhai 0.4 publishes under `lztxwd6666/shanhai-web`, not
`shanhai/shanhai`. The foreground runner does not rewrite an existing
project across module names. Work in a copy first and make a separate
SQLite-aware backup of any data you want to keep; do not run this rehearsal
against your application database.

1. Keep your project's own `name` in `moon.mod`. Replace only its Shanhai
   dependency with the current registry release, for example
   `"lztxwd6666/shanhai-web@0.5.0",`.
2. In `cmd/main/moon.pkg`, change each Shanhai package import from
   `shanhai/shanhai/<package>` to `lztxwd6666/shanhai-web/<package>`,
   including the `testkit` import inside the white-box test block. Keep
   package suffixes, aliases, and the rest of the manifest. If you have
   app-owned packages, check their imports separately.
3. Set the second member of `moon.work` to the relative path to the new
   Shanhai source checkout, leaving `"."` as the first member. If the
   checkout stayed at the same path, no workspace change is needed.
4. From the new checkout run `python3 -B scripts/shanhai.py tasks-check
   /path/to/copied-app --dependency-plan`. From the copied app run
   `moon build cmd/main --target native --frozen --deny-warn`, then check
   startup and ordinary reads/writes on a disposable SQLite database.

These are dependency path edits, not a replacement of your routes, model
or migration files. If a customized project is outside the starter shape,
use the normal Moon commands; this migration does not expand what `dev`
accepts.

To reproduce the native handoff, export an existing local copy of old
commit `501e66973fbf6e3a6e21306cf19c4dadb8ec3990` to a separate directory,
then run from the new checkout:

```sh
python3 -B examples/tasks/verify_namespace_upgrade.py /path/to/old-source-export
```

The fixture generates and builds with the old checkout, saves one task
over owned IPv4 loopback, changes only the three manifests listed above,
then builds with the new checkout. It retrieves and updates the same task,
independently verifies SQLite, and checks that the local application edit
and other MoonBit source bytes survived. It does not contact the registry.

## Run the foreground development loop

On Linux with Moon and procfs available (plus SQLite for Tasks), use a trusted project
generated by `shanhai.py new` from this checkout and choose an unused port:

```sh
python3 scripts/shanhai.py dev ../my-service --port 8080
```

From the generated project root, use `.` for the project path. For a sibling
checkout named `shanhai-web`:

```sh
python3 ../shanhai-web/scripts/shanhai.py dev . --port 8080
```

### Project-local development settings

For a reusable local setup, place `shanhai.dev.json` in the generated
project root. Both the Tasks and minimal foreground starters read it at
startup and watch for saved changes. It is not a production configuration file.
To run a newly generated Tasks or minimal binary directly from an explicitly
selected file, use `--config PATH` as shown in its README. That native path
does not run this supervisor, watch the file or discover `shanhai.dev.json`. The legacy
two-argument `new-project.sh` minimal template is unchanged.

```json
{"port": 8081, "max_connections": 32, "head_timeout_ms": 5000}
```

Start Tasks with `python3 scripts/shanhai.py dev ../my-service`, or add
`--starter minimal` for a minimal project. Either a project port or
`--port` is required; an explicit flag overrides a **valid** file port.
Other optional settings are `body_timeout_ms` and `idle_timeout_ms`.
Use JSON integers: port is 1024–65535, and each limit is 1–2147483647.
Omitted limits keep the framework defaults. The file must be a regular
UTF-8 JSON object of at most 4 KiB; unknown or repeated keys fail startup.
It cannot set host, shutdown policy, credentials, database paths, commands,
or arbitrary environment variables. The worker still binds only loopback.

Save changed limits to restart the worker **on the same port**. With no
source changes, the supervisor reuses the compiled program; the session's
private Tasks database and token survive. This is a worker restart, not an
in-process reload or a zero-downtime handoff. Formatting and key order alone
do not restart the worker. An invalid save leaves the current worker running
and delays pending source changes until the file is valid again.

If the file supplied the port, keep that port in the file: changing or
removing it requires restarting the foreground command. With an explicit
`--port`, a valid file port remains ignored; deleting the file restores
default limits. Run `python3 -B examples/tasks/verify_dev_profile_reload.py`
to verify a limit-only restart, unchanged authenticated data, and invalid-save
handling over real HTTP. The minimal startup check is
`python3 -B examples/minimal/verify_dev_profile.py`.

### Minimal HTTP starter

For a project created with `new --starter minimal`, the foreground command
recognizes the root-package layout when `--starter` is omitted:

```sh
python3 scripts/shanhai.py dev ../my-service --port 8080
```

You can still explicitly choose `--starter minimal`. Automatic selection
requires regular, non-symlink root `moon.mod`, `moon.work`, `moon.pkg` and
`main.mbt` files. A regular Tasks entry marker (`cmd/main/moon.pkg` or `cmd/main/main.mbt`)
keeps the existing Tasks default, even during a partial save or with a root
package. An incomplete root layout also falls back to Tasks. This only selects the profile and
does not relax the generated-source/workspace checks.
The minimal profile supports only the unified Python CLI starter;
projects emitted by `scripts/new-project.sh` continue to use `moon run .`.

Or copy the foreground command in the generated project's README and run
it from that project root. Its shell-quoted checkout path matches the
generated `moon.work`, even for nested projects or checkout names containing
spaces or apostrophes. Choose an unused port if 8080 is already taken.

For a newly generated unified minimal service, preflight its direct binary
settings without binding a port. From the project root:

```sh
moon run . --target native --frozen -- --check-config
moon run . --target native --frozen -- --check-config --config ./listener.json
```

The second command takes an explicit, existing listener profile; both apply
the same SHANHAI_* environment overrides as direct serving and check the
numeric TCP address and resource limits. A successful preflight does not
check port availability or start a listener. Older generated code and the
legacy shell starter are not rewritten. Verify the generated native config
checks and serving path with
`python3 -B scripts/scaffold/verify_listener_profile.py --starter minimal --release`
from the framework checkout.

Edit `main.mbt` (or another regular, non-test MoonBit file at the project root).
Keep the generated module, paired workspace members, and package manifest
intact except for the optional first-party middleware import below.
The watcher snapshots and builds privately, restarts the owned IPv4
loopback worker after a stable save, and keeps the last good worker on
a build failure. It does not create a Tasks token or SQLite file, and
`--with-domain` is Tasks-only. Omitted `--starter` still selects Tasks for
generated Tasks projects.

Run `python3 -B examples/minimal/verify_dev.py --auto-starter` to verify
the implicit minimal profile, exact HTTP output before and after a
saved edit, and process and port cleanup.

### Add middleware to the minimal starter

For a generated minimal service, add this exact unaliased import to the
runtime `import { ... }` block in `moon.pkg`, immediately before the
`server` import:

```text
  "lztxwd6666/shanhai-web/middleware",
```

To apply security headers to the local plaintext service, add this layer
immediately after `@web.App::new()` in `minimal_app()` and keep the existing
route chain:

```moonbit nocheck
.wrap(@middleware.security_headers(config=@middleware.SecurityHeaders::plaintext()))
```

The direct binary, the foreground worker and TestKit use the same app.
The plaintext preset omits HSTS; review the [security middleware settings](../middleware/README.mbt.md)
for your deployment. Only this exact additional runtime import is accepted
by the minimal foreground profile. The optional generated whitebox imports
remain test-only; other manifest edits and additional packages still require
ordinary Moon commands.

Run `python3 -B examples/minimal/verify_middleware.py` from the framework
checkout to verify the generated TestKit routes, direct native HTTP, and
the same headers before and after an owned foreground reload.

### Test a fresh minimal starter

Projects generated by the unified Python CLI include `app_wbtest.mbt`.
From the project root, run:

```sh
moon test . --target native --frozen
```

The test sends in-process requests to the same `minimal_app()` the listener
uses and checks the greeting and a route parameter. TestKit does not bind
a port. The foreground dev loop ignores test files and stages only runtime
imports; previous unified starter manifests still work. The shell generator
is unchanged.

### Add a GET handler to the minimal starter

From the root of a project created by the unified CLI, preview or create a
registrar for a resource:

```sh
python3 ../shanhai-web/scripts/shanhai.py generate-handler --name catalog
python3 ../shanhai-web/scripts/shanhai.py generate-handler --name catalog --output catalog.mbt
```

The first command prints MoonBit source. The second creates a new runtime
source file alongside `main.mbt` and refuses to replace an existing path.
Hidden names and test-only `*_test.mbt` or `*_wbtest.mbt` names are rejected:
they cannot supply a registrar to the foreground runtime package. In
`main.mbt`, edit `minimal_app()`:
add `let app =` before the existing `@web.App::new()` builder and its route
chain, then add `register_catalog(app)` as the final expression. Leave the listener's
`let app = minimal_app()` unchanged. The listener and in-process TestKit tests
now see the same routes. The command does not modify `main.mbt`.
The generated GET `/catalog/{id}`
returns a JSON object with `id` and `resource`; adapt the handler to your app.
Use the same `dev --starter minimal` command after saving the attachment.

Run `python3 -B examples/minimal/verify_dev.py --generated-handler` for the
complete preview, export, and shared route walkthrough: TestKit and the live
worker both check the exact catalog response; a source edit then reloads the
worker and serves the updated response.

The starter already registers GET `/users/{id}`. Choose a new resource name
to add a route. If you intentionally want to **replace** the built-in users
route instead, generate:

```sh
python3 ../shanhai-web/scripts/shanhai.py generate-handler --name users --output users.mbt
```

In `minimal_app()`, remove the entire original
`.try_get("/users/{id}", ...)` registration, retain GET `/`, bind the remaining
app to `let app = ...`, and return `register_users(app)`. In the generated
`app_wbtest.mbt`, change the expected body for GET `/users/7` to
`{"id":"7","resource":"users"}`. Keep the greeting test unchanged.
Appending both users handlers creates an unreachable registration and the
server refuses to start. The previous TestKit expectation and the
listener-only `--check-config` can still pass, so neither alone establishes
that the duplicate route can serve. Run
`python3 -B examples/minimal/verify_replace_users.py` from the framework
checkout for the actual duplicate-startup refusal and corrected TestKit
and owned HTTP verification.

### Tasks watcher

The command binds only IPv4 `127.0.0.1` and runs in the foreground. Edit
`cmd/main/routes.mbt`, `store.mbt`, or another regular MoonBit source directly
in `cmd/main`. The watcher reuses the build-only input scanner, compares
two stable observations of a changed snapshot, and builds each observed
revision once. By default it does not track tests, other packages, or changes
in the linked framework; restart the command after changing the framework checkout.
By default the watcher lists only the project root, `cmd`, and `cmd/main`. The 512-entry
scan budget applies to those directory listings, not to files inside unrelated
trees such as `docs/`. Selected inputs are bounded to 64 files and 2 MiB.
Symlinks are not staged.

The generated `moon.mod`, `cmd/main/moon.pkg`, and `cmd/main/main.mbt` must
retain their starter shape. Earlier canonical entry points (without the TCP
configuration preflight or without `--check-existing-db`) also stage unchanged;
staging does not upgrade their behavior. Without `--with-domain`, the only extra package
imports accepted by `dev` are the exact first-party lines below, either independently or together in
this order, between the server and validation imports in `cmd/main/moon.pkg`:

```text
  "lztxwd6666/shanhai-web/sse",
  "lztxwd6666/shanhai-web/template",
```

For a small app-owned business logic package, use `--with-domain` when
starting the trusted generated project:

```sh
python3 scripts/shanhai.py dev ../my-service --port 8080 --with-domain
```

Before starting, create `domain/moon.pkg` with
this exact single line and a final newline:

```text
supported_targets = "-all+native"
```

Add regular MoonBit sources directly in `domain/` and put the exact import
of the declared local module's `domain` package as the first line inside
the main `import {` block (e.g. `"local/my-service/domain",`). Use `@domain`
from the route code. The flag extends the existing watch and capture rules
to this one fixed package; both packages share the 512-entry, 64-file, and
2 MiB limits. Tests, nested packages, C files, and unrelated directories
are not staged. The domain manifest accepts no extra imports, build
configuration or external dependencies. The optional first-party SSE
and template lines in the main manifest remain supported.

Run `python3 -B examples/tasks/verify_dev_domain.py` for an owned loopback
example that extracts new task-title normalization into `domain/`, edits only
that package, and checks the changed title on a newly created task. The old
task, development token, and original manifests remain unchanged.

The captured packages are staged unchanged; other imports, aliases or manifest
configuration edits remain outside this dev slice. If only the paired checkout release changes,
`dev` accepts the exact generated module manifest at its recorded release
and writes the current checkout version into the private staged manifest.
The project manifest remains unchanged. This follows the pinned local
workspace member; it does not update project dependencies or migrate an
incompatible starter. As in `tasks-check`, whitespace changes and the trailing
array comma written by `moon fmt` in `moon.work` are accepted for both the
Tasks and minimal starters as long as both generated workspace members are
unchanged. The command never follows paths from that manifest; it writes a fresh workspace
in the private staging directory. It stages the selected source privately and builds only `cmd/main` with fixed Moon arguments and
`--frozen`. Relative `PATH` entries and a relative `MOON_HOME` use the directory
from which you launch the command, not the staging directory. If Moon cannot
be found, check `moon --version` from that directory. It does not run arbitrary
configured commands. This is not a
sandbox: only build and run code from projects and checkouts you trust.

Run `python3 -B examples/minimal/verify_dev.py --formatted-workspace` and
`python3 -B examples/minimal/verify_dev.py --profile tasks --formatted-workspace`
to verify the actual formatter output, owned HTTP startup and reload, and
unchanged workspace files during `tasks-check` and `dev`, with a disposable
paired source checkout so the formatter does not edit your checkout.

If a save supersedes the first successful build before a worker starts,
`dev` discards it and rebuilds once from a stable revision. An initial
compilation failure still exits. Run `python3 examples/tasks/verify_dev.py
--save-during-startup` to reproduce an edit during the initial build.

A failed rebuild or invalid input leaves a running worker in place. The
command reports the error without retrying that same saved revision. The
first structured Moon compiler error referring to a captured app source
uses its original absolute file path and location, not a path relative to
the launch directory or the disposable build. Unrelated diagnostics are
not mapped; source context is not printed. Verify the ordinary compiler
error and subsequent successful reload from a separate working directory
with `python3 -B examples/tasks/verify_dev.py --diagnostic-path-only`. After
a successful build, the old worker stops and the new one must own the chosen
loopback listener within five seconds. If a replacement fails to start,
`dev` reaps it, keeps this session's SQLite file and token, and waits
without a listener until another stable save. If an already-ready worker
exits, dev reports its exit status, reaps it, and keeps the same session waiting
for a new stable saved revision; it does not repeatedly restart unchanged code.
Failure to start the first worker still exits. There is no automatic restart of the old binary,
database rollback, or zero-downtime reload. The build timeout is 45 seconds;
stopping a worker allows three seconds before a forced stop.

The service gets a new private SQLite file and a temporary development token
for this run, reused across successful restarts. It ignores existing
`TASKS_DB` and `TASKS_TOKEN` settings and does not read `.local-token`. Use
the token file path printed by the command for authenticated local requests;
the token value itself is not printed. Ctrl+C or SIGTERM stops the owned
child and removes the temporary state. This is for local development,
not a daemon, production supervisor, or persistent database.

To verify the release-only checkout update on a disposable project, run
`python3 -B examples/tasks/verify_dev_upgrade.py`. It starts the owned local
worker, verifies one normal reload, and checks that the original generated
manifest stays byte-identical.

To verify the optional first-party template import, run
`python3 -B examples/tasks/verify_dev.py --template-import-only`. The
disposable generated app adds the import after startup and renders real HTML
with an escaped value, keeps the original authenticated row and token after
reload, and checks that staging and the native package check leave the
source manifests unchanged.

Run `python3 -B examples/tasks/verify_dev.py --combined-imports-only` to
verify both imports together. An independent HTTP/1.1 client checks escaped
HTML and reads one finite SSE event from the disposable Tasks worker after
reload. The fixture also checks the existing authenticated row and token, and
that staging and the native package check leave the source manifests unchanged.

To reproduce the live loop, run `python3 examples/tasks/verify_dev.py`. It
uses the command printed by `new` from another working directory, starts
with 513 ignored documentation files, and creates a task using the disposable
token. It reads the same task after a failed build, a successful worker
restart, and recovery from a replacement that exits before listening, using
the original token throughout that foreground session. It then interrupts
the CLI and verifies clean exit, removal of temporary state, and reuse of the
same port by a new session with a fresh token and an empty task list.

For the narrower ready-worker lifecycle check, run
`python3 -B examples/tasks/verify_dev.py --ready-worker-stop-only`.
It sends ordinary SIGTERM to the verified child worker, checks that the
supervisor remains idle without a listener or respawning unchanged inputs,
then saves one valid edit and reads the original task using the original token.
This checks the local supervisor behavior, not protocol-level drain.

## Generate a model from a local SQLite snapshot

**Scope:** `generate` and `migrate` accept only explicit local SQLite snapshot
files. There are no `--postgres` or `--mysql` backend flags; unknown flags are
rejected by argparse before any file is opened. PostgreSQL and MySQL live
introspection is available through `@postgres.render_table_source` and
`@mysql.render_table_source`.

Supply the local database file, a supported `STRICT` table in `main`, and an
explicit MoonBit type name. Use an uppercase ASCII initial followed by ASCII
letters or digits; a reserved type name like `String`, `Int64`, or `Error` is
not a valid record declaration. The default prints source so you can review it:

```sh
python3 scripts/shanhai.py generate --sqlite ./notes-copy.sqlite3 --table notes --name Note
```

Use `--view catalog --name CatalogRow` instead of `--table` for a read-only
row decoder from a main-schema SQLite view. The exporter uses only supported
types reported by SQLite, treats all view result fields as nullable,
and emits no writable table factory. Preview, export, check and diff use
the same snapshot and formatting rules.

To save the same output, add `--output ./note.mbt`. The destination must be
new; the command publishes the complete source without replacing any file.
The generated program uses the `lztxwd6666/shanhai-web/db` package as `@db`.

Check an existing generated file instead of printing or exporting a model:

```sh
python3 scripts/shanhai.py generate --sqlite ./notes-copy.sqlite3 --table notes --name Note --check ./note.mbt
```

The CLI pipes generated source through `moonfmt` from the MoonBit toolchain
on `PATH`. Preview, export, and check use the same formatted bytes: running
`moon fmt` with the same toolchain does not make a fresh model stale. If you
generated a file before formatting was added, format it or regenerate it once
before checking. `--check` exits `0` silently for an exact match, `3` for a difference, `1`
when it cannot finish the check, and `2` for incorrect arguments. It checks
only the named existing regular file; it does not follow a final symlink,
create a model, or modify either input. It cannot be used with `--output`.
The comparison includes line endings and whitespace, not just equivalent
MoonBit or SQLite schemas. To see what changed without exporting another
file, use a read-only unified diff:

```sh
python3 scripts/shanhai.py generate --sqlite ./notes-copy.sqlite3 --table notes --name Note --diff ./note.mbt
```

`--diff` is silent and exits `0` on an exact match. On drift it prints a
unified diff to stdout and exits `3`. It does not write either input, or
combine with `--check` or `--output`. Both inputs must be UTF-8 source of at
most 256 KiB and 1,024 lines each. Use `--check` for larger files when you
only need a freshness result. A changed input or unsupported comparison
exits `1` without printing a partial diff.

Use a quiescent, trusted rollback-journal SQLite file (3.37+), or a consistent
copy prepared separately. The command copies at most 64 MiB to a private
temporary directory, rejects WAL headers and journal sidecars, and opens only
the private copy with SQLite in read-only mode. Change checks during the copy
are not a synchronization guarantee. Do not point it at a busy application
or production database. Moon builds the fixed native generator in temporary
storage with `--frozen`; the command does not run migrations or start services.

See the [supported table shapes](../db/sqlite_codegen/README.mbt.md). Run
`python3 examples/sqlite_model/verify.py` to create a disposable fixture,
verify that `--output` writes the exact preview bytes without changing the
database, compile the exported file as-is, and verify the typed writes with
independent SQLite readback. The generated `WITHOUT ROWID` fixture also
checks that `Table::delete_get` returns the exact removed record and that a
decoder-rejected deletion preserves the other row and its blob. The
STORED-column fixture verifies recomputation after a typed update, direct
assignment refusal, and independent SQLite readback. The [reviewed-copy
fixture](../examples/sqlite_model/verify_freshness.py) adds a VIRTUAL column,
checks that the regenerated model exposes it without permitting direct writes,
and verifies recalculation on the migrated copy without modifying the source.

For an end-to-end starter example, see the [Tasks STRICT copy rehearsal](../examples/tasks/README.md#rehearse-a-strict-model-on-a-new-copy).
It leaves the original ordinary table and v1 ledger untouched, reviews a
fixed v2 conversion on a new disposable file, and compiles the generated
schema/decoder into the HTTP app. The independent client confirms the
retained task and nonreused AUTOINCREMENT ID; the generated model still
matches the final snapshot.

If the named database changes while generating or a SQLite sidecar appears and
remains, the CLI rejects the captured result as an input error, not model
drift. Close writers and run the command again on a stable snapshot.

The file-backed model checker also shows how to re-read a trigger-derived
value on the borrowed connection before deciding to commit. Its independent
SQLite reader verifies that the rejected insert left no row behind.

Like migration preview, generate resolves relative MoonBit toolchain paths
from your invocation directory, for both Moon and `moonfmt`.

To verify freshness across a local migration rehearsal, run
`python3 examples/sqlite_model/verify_freshness.py`. It creates a disposable
SQLite schema, applies one reviewed migration to a separate file, and checks
that the old model differs, shows the added field in a unified diff, and
checks that the regenerated model matches.

Run `python3 examples/sqlite_model/verify_snapshot_refusal.py` to verify that
`generate --check` and `migrate --review-copy` reject a closed WAL database
even when its SQLite sidecars are absent. The same runnable example checkpoints
and closes a disposable WAL database, uses SQLite's backup API to create a
separate file, and switches only the copy to DELETE journal mode. It checks that
`generate --output` and `generate --check` accept the copy and that the source
bytes and data stay unchanged. Use this example only for a fully checkpointed,
closed fixture with no sidecars or other writers. Its immutable source connection
does not detect concurrent changes; do not apply it to an active database or
simply copy a database file while WAL is in use.

## Preview pending SQLite migrations

**Scope:** this command accepts only explicit SQLite snapshots; it has no
PostgreSQL or MySQL backend flags. The MySQL migration execution runner is
unsupported in 1.x (MySQL DDL implicitly commits); only read-only
`migration_status` / `migration_forward_preview` exist for MySQL.

From a trusted checkout, supply a quiescent rollback-journal database copy
and one `--step VERSION NAME SQL_FILE` per migration in the complete candidate
plan, including the applied prefix when the database already has a
`schema_migrations` ledger:

```sh
python3 scripts/shanhai.py migrate --sqlite ./release-copy.sqlite3 \
  --step 2 "Create notes" ./migrations/002-notes.sql \
  --step 5 "Create work log" ./migrations/005-work-log.sql
```

Alternatively, save the same complete list in `migrations/plan.json`:

```json
{"schema_version":1,"steps":[["2","Create notes","002-notes.sql"],["5","Create work log","005-work-log.sql"]]}
```

Run this instead of the repeated flags:

```sh
python3 scripts/shanhai.py migrate --sqlite ./release-copy.sqlite3 \
  --plan ./migrations/plan.json
```

The UTF-8 JSON
file must be a regular file (no final symlink), at most 64 KiB. Each SQL_FILE
is a sibling filename relative to the manifest, not the working directory.
The usual step validation, SQL size limits and exact checksums still apply,
and `--plan` cannot be combined with `--step`. The captured SQL and step
descriptions form the same plan for review and copy-only application;
the existing explicit review digest is still required.

If version 2 was applied with the matching SQL and version 5 is pending, the
result is:

```json
{"schema_version":1,"pending":[{"version":"5","name":"Create work log"}]}
```

Entries are in ascending version order. Versions are canonical signed 64-bit
decimal strings; the JSON keeps them as strings to preserve precision. A
successful comparison with nothing pending returns `"pending":[]`. For shell
checks, add `--exit-code-on-pending` to the read-only preview command. The
JSON stays unchanged: exit `3` means pending migrations, `0` means none.
Without the flag either successful report exits `0`. A missing
ledger on a database with schema objects, a missing checksum column, changed or
unverified checksums, unknown ledger versions, or a gap in the applied prefix
causes a nonzero exit and no report.
Numeric version gaps are allowed. Labels may change without changing SQL
identity.

To preview a first migration, supply an existing, closed SQLite file with a
valid database header and no objects in its main schema. For example, run
`VACUUM` on a new disposable database and close it. The default preview lists
every supplied step as pending without creating a ledger. A nonexistent or
zero-byte file does not qualify. To apply a first plan, use the explicit
review and digest-gated disposable copy workflow below.

Before printing the report, preview checks that the named database still
matches the captured file and has no SQLite journal sidecars. If the named
file was replaced during preview, the command fails without printing stale
JSON; rerun against the intended stable snapshot. This check does not lock
the source or make it safe to read a busy database.

The preview reads only the listed regular UTF-8 SQL files (no final symlinks).
The limit is 64 steps, 128 UTF-8 bytes per name, 256 KiB of SQL per step, and
1 MiB of SQL total. SQL is passed as text for checksums, not run or syntax
checked; even changing line endings changes SQL identity. Like `generate`,
the command rejects WAL and SQLite journal sidecars and opens only a private
copy (up to 64 MiB) read-only. File-change checks are not a concurrency
guarantee. Do not target a busy or production database. The fixed native
preview builds in temporary storage with `--frozen`; default preview never
writes a ledger, applies SQL, or rolls back. It is not schema validation.

Run [the disposable SQLite fixture](../examples/sqlite_migrations/README.md)
to verify the CLI against an independently seeded ledger.

### Apply to a new disposable copy after review

Use the same trusted snapshot and full migration plan as for preview. Review
an explicit **new file** destination and inspect the pending steps and the SQL
files before proceeding:

```sh
python3 scripts/shanhai.py migrate --sqlite ./release-copy.sqlite3 \
  --step 2 "Create notes" ./migrations/002-notes.sql \
  --step 5 "Create work log" ./migrations/005-work-log.sql \
  --review-copy ./rehearsal.sqlite3
```

The forward review adds resolved `source` and `destination` paths, a
`review_sha256`, and `pending_checksums` to the preview JSON. Each checksum
entry pairs a pending `version` with the `sha256` of its captured SQL bytes,
in pending order; compare entries to see which file changed, even when its
version and name stayed the same. The SQL itself is not printed. Only the
overall `review_sha256` is accepted for approval. If the review matches what
you intend, put that digest in `REVIEW_SHA256` and repeat the command with:

```sh
python3 scripts/shanhai.py migrate --sqlite ./release-copy.sqlite3 \
  --step 2 "Create notes" ./migrations/002-notes.sql \
  --step 5 "Create work log" ./migrations/005-work-log.sql \
  --apply-copy ./rehearsal.sqlite3 --approve-review "$REVIEW_SHA256"
```

Changing the captured database bytes, any migration version/name/SQL, or
either resolved path invalidates the review. A digest is a consistency check,
not a signature or lock on the source. Use a stable, non-production snapshot
and trusted directories throughout. The new destination must not already
exist or be a SQLite sidecar. This CLI does not open the original with SQLite
or offer in-place apply. Do not point it at a running service's database.

The tool rechecks the existing ledger and runs `@db.run` inside one outer
writer transaction on the private working copy. For a valid database with
no main-schema objects, forward review lists all steps as pending and apply
creates the first ledger only on the new copy. A populated schema without a
ledger still refuses review. This does not relax the ledger requirements for
reverse rename. Before publishing, the tool checks the final ledger and
runs SQLite's [foreign-key check](https://sqlite.org/pragma.html#pragma_foreign_key_check)
on the main database. Any remaining violation, including one inherited
from the source snapshot, prevents publication. Forward apply and both
supported inverses also require
one `ok` row from SQLite's [`quick_check(1)`](https://sqlite.org/pragma.html#pragma_quick_check)
on the writable scratch copy with CHECK evaluation enabled. It catches issues
such as an inherited CHECK violation, but does not verify UNIQUE constraints
or compare index entries with table contents. It is not a full integrity check.
Forward apply also prepares every final main-schema view on the writable
scratch connection, without executing the view queries. A removed table
can otherwise leave an unreadable view even when `quick_check` succeeds.
Only the final state is checked: a later reviewed step may repair a view.
If any final view cannot prepare with the local SQLite runtime, including
because an application-defined function is unavailable, no copy is published.
Review still only reports the ledger; this preparation check does not
execute triggers or application-defined functions or certify all dependencies.
On success the tool restores rollback-journal mode, publishes the
separate file with mode 0600 without replacing anything, and reports the
applied versions. A migration failure does not publish a partially migrated copy. The finished copy must
also fit the 64 MiB snapshot limit. Moon's frozen build is limited to 45
seconds and the native apply command to 30 seconds. Migration preview and
copy rehearsal resolve relative `PATH` entries and `MOON_HOME` from the
directory where you invoke the CLI, even though Moon builds in the checkout.

Use only **trusted developer SQL**, with ordinary DDL and DML for this
database. Do not put transaction control, statements requiring execution
outside a transaction, ledger modifications, or SQL that accesses other files
or databases in migration files. The native runner is not a sandbox and does
not enforce that boundary for arbitrary SQL; those effects are not made safe
by staging a copy. This is a local rehearsal, not a production migration,
backup, schema-equivalence check, or rollback procedure.

Verify the workflow with `python3 examples/sqlite_migrations/verify_copy.py`
and the final-view check with
`python3 -B examples/sqlite_migrations/verify_forward_views.py`. Besides the
ordinary forward rehearsal, the CLI offers tightly structured latest-step
inverses on an explicit new copy: `--reverse-rename VERSION TABLE FROM TO`
and `--reverse-index VERSION TABLE INDEX COLUMN`. Index reversal supports
only one matching ordinary nonunique/nonpartial ascending single-column
CREATE INDEX step; the reviewed operation is a generated main-qualified DROP
INDEX with catalog declaration and full forward-plan digest. It removes the
latest verified ledger row on the copy, verifies integrity, and makes the
step pending for forward replay. Review and apply first prepare all main
views using the local SQLite runtime; apply checks them again after index
removal before publishing. A dependent view using `INDEXED BY` can make
apply refuse a plan that passed read-only review. The checks never execute
the view queries, triggers or application-defined functions, and do not
certify all application dependencies. It does not accept arbitrary DOWN files.
See the [disposable index workflow](../examples/sqlite_migrations/README.md#rehearse-removing-one-latest-ordinary-index).

## Preview one additive SQLite schema change

Compare two explicit trusted, quiescent rollback-journal snapshots with
Python SQLite 3.37 or newer:

```sh
python3 scripts/shanhai.py schema-diff --from before.sqlite3 \
  --to desired.sqlite3 --table products
```

This prints one proposed `ALTER TABLE ... ADD COLUMN` statement when a
main-schema STRICT table gains one ordinary nullable `INT`, `INTEGER`,
`REAL`, `TEXT` or `BLOB` column without a default. It also supports one `INT` or `INTEGER NOT NULL DEFAULT`
column with a canonical signed 64-bit decimal integer literal, such as
`attempts INTEGER NOT NULL DEFAULT 0`. Existing rows and subsequent inserts
that omit the column read that default. Expressions and other default
types are not supported. Table and column names must still be simple
lowercase ASCII identifiers, starting with a letter or underscore as in
generated SQLite models. This preview limits names to 63 characters. Names
starting with `sqlite_` and the migration ledger table remain excluded. The new column may
be bare or standard double-quoted:
a desired `ADD COLUMN "order" INTEGER NOT NULL DEFAULT 0` produces the
quoted statement, not an invalid bare keyword. Quoting alone does not admit
additional constraints, arbitrary names, or other SQL formatting.
The command rehearses the proposed statement on a private in-memory copy of
the bounded baseline. Its resulting table declaration and all other catalog
objects must match the target byte-for-byte. For example, moving
`COLLATE NOCASE` from an existing column to the new column is not an addition,
even if both snapshots report the same column types. This is not general schema
equivalence, data comparison, or a migration executor. Compare snapshots
that differ only by the intended ALTER; unrelated formatting is not
normalized. The command does not edit snapshots, save SQL, or update a ledger.
It accepts two files up to 64 MiB each, up to 256 catalog objects, 128 columns
on the chosen table, and 64 KiB per catalog SQL declaration.

Review and save the suggestion as a new explicit migration step, then use
the existing `migrate --review-copy` and digest-gated `--apply-copy` flow.
`python3 -B examples/sqlite_migrations/verify_schema_diff.py` runs the full
workflow on disposable files.
`python3 -B examples/sqlite_migrations/verify_schema_diff_underscore.py`
also verifies the `_notes` table and quoted `_revision` column, exact-schema
reviewed copy, regenerated model and typed write on the copy.

## Check a reviewed forward copy against a desired schema

Add `--expect-schema desired.sqlite3` to both forward `--review-copy` and
`--apply-copy` commands. Use a trusted, quiescent rollback-journal SQLite
snapshot. The review digest binds its exact path and bytes; review alone
does not run the migration or certify a match. Apply compares the private
result's exact main catalog (object type, name, owning table and SQL,
including the migration ledger declaration) before publishing the new file.
The result reports `schema_matches: true` only when the check passes.

The comparison ignores root pages and row data, and does not normalize SQL
or prove semantic equivalence. Both the desired snapshot and the migrated
copy are bounded to 64 MiB, 256 objects and 64 KiB per declaration. Neither
source snapshot is modified. This is forward-only and does not change
the existing reverse-rename or reverse-index operations. Verify with
`python3 -B examples/sqlite_migrations/verify_expected_schema.py`.

## Compare several explicit modules

For an app and a sibling checkout, save one baseline per module with `inputs`.
Then compare both together; each `--module` names a result, a local module
directory, and that module's saved snapshot:

```sh
python3 scripts/shanhai.py workspace-plan \
  --module app ../my-service "$APP_SNAPSHOT" \
  --module framework . "$FRAMEWORK_SNAPSHOT"
```

The top-level `rebuild` is true if any listed module has tracked changes.
`modules` contains each original input plan, keyed by label in sorted order.
Pass up to four modules with distinct labels. Each uses the original scanner
and snapshot limits; an invalid comparison produces an error instead of a
partial report.

By default a valid comparison exits zero whether or not any module changed.
For a shell check, add `--exit-code-on-change`. It exits 3 when at least one
listed module has tracked changes and 0 when none do, with the same JSON in
either case. A scan or baseline failure still exits 1 without a plan, and
invalid command-line arguments still exit 2.

To include tests in a workspace comparison, capture each module baseline with
`inputs --include-tests` and add `--include-tests` to `workspace-plan`. All the
listed baselines must use the same mode; a mixed set is rejected without a
partial report. `tasks-check --plan-against` still uses build-only baselines.

This command does not read `moon.work` to find members, infer dependencies,
update snapshots, or start a build. Only the explicitly listed modules are
covered.


## Start with a minimal HTTP service

From a full Shanhai checkout, generate a dependency-light service without
invoking Moon or consulting a registry:

```sh
python3 -B scripts/shanhai.py new --starter minimal ../my-service
cd ../my-service
moon run . --target native --frozen
```

The new directory uses the local checkout as a workspace member and includes
a text homepage and a JSON `/users/{id}` route. The generator refuses existing
destinations. Omit `--starter minimal` for the Tasks API with SQLite. The
generated Tasks README starts with local checks and links back to its
actual paired checkout.
