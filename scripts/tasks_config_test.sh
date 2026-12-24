#!/bin/sh
# Exercise configuration and SQLite runtime preflights through a generated Tasks app.
set -eu
unset CDPATH
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-tasks-config.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

python3 scripts/shanhai.py new "$tmp/app" > "$tmp/scaffold.log"
grep -Fq -- "-- --check-config" "$tmp/scaffold.log"
fixture_token=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
# Even a regression that tries to serve cannot open this database or bind.
fixture_db=$tmp/absent-parent/tasks.sqlite3
fixture_host=127.0.0.1

run() (
  cd "$tmp/app"
  unset SHANHAI_HOST SHANHAI_MAX_CONNECTIONS SHANHAI_HEAD_TIMEOUT_MS \
    SHANHAI_BODY_TIMEOUT_MS SHANHAI_IDLE_TIMEOUT_MS SHANHAI_REUSE_PORT \
    SHANHAI_SHUTDOWN_TIMEOUT_MS
  export TASKS_TOKEN="$1" TASKS_DB="$2" SHANHAI_PORT="$3" SHANHAI_HOST="$fixture_host"
  shift 3
  timeout 30s moon run cmd/main --target native --frozen \
    --target-dir "$tmp/build" -- "$@"
)

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

run "$fixture_token" "$fixture_db" 8080 --check-config > "$tmp/valid.log" 2>&1 || {
  cat "$tmp/valid.log" >&2
  fail 'check-config rejected valid settings or reached runtime startup'
}
grep -Fq 'tasks: environment configuration accepted' "$tmp/valid.log"
! grep -Fq "$fixture_token" "$tmp/valid.log" || fail 'check-config printed the token'
! grep -Fq "$fixture_db" "$tmp/valid.log" || fail 'check-config printed the database path'

# The provider probe must not use these deliberately invalid service settings.
run unused-probe-token "$fixture_db" 0 --check-sqlite > "$tmp/sqlite.log" 2>&1 || {
  cat "$tmp/sqlite.log" >&2
  fail 'check-sqlite rejected a usable runtime or used service settings'
}
grep -Fq 'tasks: SQLite in-memory check passed' "$tmp/sqlite.log"
! grep -Fq 'unused-probe-token' "$tmp/sqlite.log" || fail 'check-sqlite printed the token'
! grep -Fq "$fixture_db" "$tmp/sqlite.log" || fail 'check-sqlite printed the database path'
[ ! -e "$tmp/absent-parent" ] || fail 'check-sqlite touched the database directory'

reject() {
  expected=$1
  shift
  status=0
  run "$@" > "$tmp/invalid.log" 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "expected exit 1 for $expected, got $status"
  grep -Fq "$expected" "$tmp/invalid.log" || fail "missing diagnostic: $expected"
}
reject 'TASKS_TOKEN must be 64 hexadecimal characters' invalid "$fixture_db" 8080 --check-config
reject 'SHANHAI_PORT must be between 1 and 65535' "$fixture_token" "$fixture_db" 0 --check-config
# A nonnumeric TCP host cannot bind. The same composed settings must be
# rejected before any DB access in both preflight and ordinary startup.
fixture_host=localhost
reject 'bad listen address' "$fixture_token" "$fixture_db" 8080 --check-config
reject 'bad listen address' "$fixture_token" "$tmp/should-not-open.sqlite3" 8080
[ ! -e "$tmp/should-not-open.sqlite3" ] || fail 'bad listener settings created a database'
fixture_host=127.0.0.1
reject 'TASKS_DB cannot be empty' "$fixture_token" '' 8080 --check-config
reject 'usage: tasks [--config PATH] | --check-config [--config PATH] | --check-sqlite | --check-existing-db' "$fixture_token" "$fixture_db" 8080 --check-confgi
reject 'unable to open database file' "$fixture_token" "$fixture_db" 8080
[ ! -e "$tmp/absent-parent" ] || fail 'check-config touched the database directory'
printf '%s\n' 'Generated Tasks configuration and SQLite runtime preflights passed.'
