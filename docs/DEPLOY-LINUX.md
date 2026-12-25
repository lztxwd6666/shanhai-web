# Run the Tasks starter under systemd

This example runs the [generated Tasks API](../examples/tasks/README.md) on
a Linux host with systemd. It keeps the listener on loopback, uses a
systemd-managed state directory for SQLite, and loads the bearer token from
a credential file. Put a TLS-terminating reverse proxy in front of it before
exposing the service beyond the host. The starter's shared bearer token is
not per-user authentication.

## Build and prepare

From the **generated application** directory, build the release binary:

```sh
moon build cmd/main --target native --release --frozen
```

Use the executable path reported by Moon. The framework loads SQLite at
runtime; the target host must provide a compatible `libsqlite3`. The example
files below are from the **framework checkout**.

On the host, put the verified release binary and the launcher in a directory
owned by root. Replace `TASKS_BINARY` with the path to the release artifact.

```sh
TASKS_BINARY=/path/to/main.exe
sudo install -d -m 0755 /opt/shanhai-tasks
sudo install -m 0755 "$TASKS_BINARY" /opt/shanhai-tasks/tasks
sudo install -m 0644 docs/deploy/shanhai-tasks-start.sh /opt/shanhai-tasks/start.sh
sudo install -m 0644 docs/deploy/shanhai-tasks.service /etc/systemd/system/shanhai-tasks.service
sudo install -d -m 0700 /etc/shanhai-tasks
```

On the target host, check the installed binary before provisioning credentials:

```sh
/opt/shanhai-tasks/tasks --check-sqlite
```

This runs a query against a temporary in-memory SQLite database, not the
service's database. A successful probe does not establish that the service
can open its state directory or migrate existing data.

For a separately prepared, closed and trusted existing Tasks snapshot,
the packaged binary also supports `TASKS_DB=/path/to/copy.sqlite3 /opt/shanhai-tasks/tasks --check-existing-db`.
This is a read-only table query, not a write or migration check. It is not
part of the systemd launcher, and does not replace `/readyz`.
See the [offline probe details](../examples/tasks/README.md#check-an-existing-tasks-database-before-startup).

Provision `/etc/shanhai-tasks/token` through your secret store. The file must
be owned by root, mode `0600`, with a fresh 64-character hexadecimal token
on one line. Do not copy the development `.local-token`. The unit supplies the
file via `LoadCredential`; the launcher exports `TASKS_TOKEN` only in the
service process. Do not log or dump that process's environment.

## Start and verify

Check the [unit](deploy/shanhai-tasks.service) against the systemd version on
the rollout host. `systemd-analyze verify` checks the unit, not the contents
of its credential file. At startup `ExecStartPre` runs the Tasks binary's
`--check-config` through the same launcher, with the unit's credential,
state directory, and environment. Invalid settings prevent `ExecStart` for
that attempt; check the journal for the cause. The preflight checks the numeric
TCP endpoint without binding it or opening the database. It cannot tell whether
the address is available and does not replace the readiness check.

To use an explicit nonsecret [listener profile](../server/README.mbt.md#load-nonsecret-listener-settings),
keep it in a root-owned location readable by the service's dynamic user
(for example, `/opt/shanhai-tasks/listener.json`, mode `0644`, containing
`{"max_connections":128,"head_timeout_ms":5000}`). Do not put credentials
in this file. The default unit does not discover a profile. To select one,
use a unit drop-in that replaces both commands:

```ini
[Service]
ExecStartPre=
ExecStartPre=/bin/sh /opt/shanhai-tasks/start.sh /opt/shanhai-tasks/tasks --check-config --config /opt/shanhai-tasks/listener.json
ExecStart=
ExecStart=/bin/sh /opt/shanhai-tasks/start.sh /opt/shanhai-tasks/tasks --config /opt/shanhai-tasks/listener.json
```

The launcher forwards the explicit path unchanged to the binary, with the
same credential and state settings. The unit's environment still overrides
the validated profile, including its port and shutdown deadline. An invalid
selected profile fails both commands before opening the SQLite database.
A profile change applies on restart; use the same file for both commands.

```sh
sudo systemd-analyze verify /etc/systemd/system/shanhai-tasks.service
sudo systemctl daemon-reload
sudo systemctl enable --now shanhai-tasks.service
```

Check readiness using the status and body returned by Tasks:

```sh
(
  set -eu
  body=$(mktemp)
  trap 'rm -f -- "$body"' 0
  trap 'exit 1' HUP INT TERM
  status=$(curl --disable --fail --silent --show-error --noproxy 127.0.0.1 \
    --retry 8 --retry-connrefused --retry-delay 1 --retry-max-time 10 --max-time 2 \
    --output "$body" --write-out '%{http_code}' http://127.0.0.1:8080/readyz)
  if [ "$status" = 200 ] && printf '%s' ready | cmp -s "$body" -; then
    printf '%s\n' ready
  else
    printf '%s\n' 'Tasks readiness check expected HTTP 200 with body ready' >&2
    exit 1
  fi
)
```

The check succeeds only for HTTP 200 with body `ready`. Wait for it to
succeed before the reverse proxy sends traffic. A unit that systemd reports
as running may still be starting or unable to read the database. Review diagnostics with
`sudo journalctl -u shanhai-tasks.service`.

## Rehearse the launcher locally

From the framework checkout on Linux, with Moon, Python and SQLite available:

```sh
python3 -B examples/tasks/verify_packaged_launcher.py
```

This builds a disposable generated release and runs the actual launcher with
private fixture credential and state directories. It checks that
`--check-config` passes on an already-occupied port without creating a database,
with and without an explicit listener profile. It checks that an invalid
profile fails preflight and startup without creating state. It then writes
one authenticated task using the file's port on owned IPv4 loopback,
independently reads that row from SQLite, and retrieves it after restarting
the same profiled launcher on an environment-overridden port. It also restores a SQLite backup into a separate
state directory while the original is stopped, starts with a fresh fixture
credential, and proves that a new write modifies only the restored database.
This is not a failover or a live backup test. No service is installed and systemd is not
invoked; this does not verify host unit behavior.

## Rehearse an in-flight HTTP/1.1 drain

From the framework checkout on Linux with Moon and Python 3:

```sh
moon build server/shutdown_interop --target native --release --frozen --deny-warn
python3 -B server/shutdown_interop/verify.py   _build/native/release/build/server/shutdown_interop/shutdown_interop.exe
```

The check starts a disposable fixture executable and sends it SIGTERM while
one accepted request is waiting. It requires an idle keep-alive connection
to close before allowing the active request to finish, then checks the exact
HTTP 200 body and bounded process exit. The process may retain SIGTERM status.
This verifies the native process signal and
HTTP/1.1 drain path on loopback, not the Tasks launcher, systemd, a reverse
proxy, or other protocols.

## State and shutdown

- `DynamicUser` runs the application without a persistent login account.
  `StateDirectory=shanhai-tasks` gives it a persistent, writable state
  directory even though the system is otherwise read-only to the service.
  The launcher uses that directory for `tasks.sqlite3`. Use a SQLite-aware
  backup and test its restore before a release that changes the schema.
- For a rollout, remove the instance from traffic before stopping it. The unit
  allows 40 seconds for systemd's stop operation, longer than Shanhai's
  configured 30-second drain limit. Test shutdown with in-flight requests
  on your host.
- A local readiness response does not check public TLS, reverse-proxy
  behavior, or recovery. Apply the [deployment checklist](PRODUCTION-READINESS.md)
  to the configuration you actually run.
