# Run the Tasks starter in a Linux container

This Docker example runs the [generated Tasks API](../examples/tasks/README.md)
as a nonroot user with a persistent SQLite database. The container listens on
all of its own interfaces; the example publishes port 8080 only on the host's
loopback address. Keep the container network private: other containers on
the same network can still reach its listener. Check the host firewall and
port routing as well; see [Docker's loopback publishing caveats](https://docs.docker.com/engine/network/port-publishing/).
Use a TLS-terminating reverse
proxy before exposing it beyond the host. The sample's shared bearer token
is not per-user authentication.

## Build with a small context

Build the release executable from the **generated application** directory:

```sh
moon build cmd/main --target native --release --frozen
```

The [Dockerfile](deploy/Dockerfile.tasks) uses the [Debian 13 slim image](https://hub.docker.com/_/debian). Build the
binary on a compatible Linux build host with the same CPU architecture and
a compatible libc; do not assume binaries from an arbitrary Linux host are
interchangeable. The SQLite adapter loads `libsqlite3.so.0` at runtime, so
the image installs [Debian's SQLite runtime package](https://packages.debian.org/en/trixie/libsqlite3-0),
`libsqlite3-0`, not a compiler or SQLite CLI.

From the **framework checkout**, copy only the reported release executable
and the two deployment files into a new build context. Do not build from the
generated project directory: it may contain a developer token or database.

```sh
(
  set -eu
  TASKS_BINARY=/path/to/main.exe
  CONTEXT=$(mktemp -d)
  trap 'rm -rf -- "$CONTEXT"' EXIT
  install -m 0644 docs/deploy/Dockerfile.tasks "$CONTEXT/Dockerfile"
  install -m 0644 docs/deploy/shanhai-tasks-start.sh "$CONTEXT/start.sh"
  install -m 0755 "$TASKS_BINARY" "$CONTEXT/tasks"
  docker build --tag shanhai-tasks:local "$CONTEXT"
)
```

For a deployment release, select an approved base image by digest with the
`BASE_IMAGE` build argument and record the base digest, runtime packages, and
application artifact checksum.

Check the locally built image's SQLite runtime before mounting credentials or
state. This invokes the binary directly and exits after running an in-memory
query, without starting the listener:

```sh
docker run --rm --pull=never --network none --read-only \
  --cap-drop=ALL --security-opt no-new-privileges=true \
  --entrypoint /app/tasks shanhai-tasks:local --check-sqlite
```

## Mount state and the credential

The container runs as UID/GID `10001:10001`. With a rootful Docker daemon and
no user namespace remapping, prepare a private writable state directory and
a separate directory for the credential:

```sh
STATE_DIR=/var/lib/shanhai-tasks-container
TOKEN_FILE=/etc/shanhai-tasks-container/tasks-token
sudo install -d -o 10001 -g 10001 -m 0700 "$STATE_DIR"
sudo install -d -m 0700 "$(dirname "$TOKEN_FILE")"
```

Provision `TOKEN_FILE` from your secret store as one fresh line of 64
hexadecimal characters, readable by UID 10001 and not by other local users
(for example, file owner `10001:10001` and mode `0600`). Never use the
generated `.local-token` or supply the token as a build argument. With a
rootless daemon or UID remapping, configure equivalent permissions for the
mapped IDs instead; do not grant world access to make a mount work.

Before starting the service, you can check the credential and environment
with the same image and launcher without publishing a port or opening the
SQLite database. The preflight uses a read-only state mount, so it does not
check the actual deployment's database permissions or readiness.

```sh
docker run --rm --pull=never --network none --read-only \
  --cap-drop=ALL --security-opt no-new-privileges=true \
  --mount "type=bind,src=$STATE_DIR,dst=/var/lib/shanhai-tasks,readonly" \
  --mount "type=bind,src=$TOKEN_FILE,dst=/run/credentials/tasks-token,readonly" \
  shanhai-tasks:local --check-config
```

Start the service after the configuration check passes:

```sh
docker run --detach --pull=never --name shanhai-tasks \
  --publish 127.0.0.1:8080:8080/tcp \
  --read-only --cap-drop=ALL --security-opt no-new-privileges=true \
  --tmpfs /tmp:rw,nosuid,nodev,noexec,size=16m \
  --stop-timeout 40 \
  --mount "type=bind,src=$STATE_DIR,dst=/var/lib/shanhai-tasks" \
  --mount "type=bind,src=$TOKEN_FILE,dst=/run/credentials/tasks-token,readonly" \
  shanhai-tasks:local
```

To use an explicit nonsecret [listener profile](../server/README.mbt.md#load-nonsecret-listener-settings),
prepare a regular file readable by the mapped application UID (for example
`{"max_connections":128,"head_timeout_ms":5000}`). Add the same read-only
bind mount before the image name in both Docker commands:

```sh
--mount "type=bind,src=$PROFILE_FILE,dst=/app/listener.json,readonly"
```

Then use these trailing arguments: `shanhai-tasks:local --check-config --config /app/listener.json`
for preflight and `shanhai-tasks:local --config /app/listener.json` for
startup. The launcher passes the path to the binary without changing its
credential or state handling; the selected file must validate before either
command can succeed. Do not include secrets in this file. Defaults still
come from the image environment, which overrides file fields such as port
and shutdown timeout. There is no implicit file discovery or live reload.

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

The [launcher](deploy/shanhai-tasks-start.sh) reads the credential before
replacing itself with the Tasks process. It passes the token through that
process's environment, not through the image or Docker's environment
configuration. Do not dump the application's environment.

## Verify before rollout

- Wait for the readiness check to succeed (HTTP 200 with body `ready`) before
  routing proxy traffic. Test a write in the rollout environment and confirm
  it survives container replacement
  with the same state mount. Use a SQLite-aware backup and test a restore.
- Remove the container from traffic before stopping it. The 40-second stop
  timeout exceeds the 30-second application drain limit. Check this behavior
  with a request in flight.
- Run the [deployment checklist](PRODUCTION-READINESS.md) on the host and
  image you ship, including proxy, TLS, and recovery checks. A healthy local
  request does not establish those results.
