#!/bin/sh
# Exercise configuration validation through a disposable generated Tasks app.
set -eu
unset CDPATH
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-tasks-config.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

python3 scripts/new.py "$tmp/app" > "$tmp/scaffold.log"
grep -Fq -- "-- --check-config" "$tmp/scaffold.log"
fixture_token=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
# Even a regression that tries to serve cannot open this database or bind.
fixture_db=$tmp/absent-parent/tasks.sqlite3

run() (
  cd "$tmp/app"
  unset SHANHAI_HOST SHANHAI_MAX_CONNECTIONS SHANHAI_HEAD_TIMEOUT_MS \
    SHANHAI_BODY_TIMEOUT_MS SHANHAI_IDLE_TIMEOUT_MS SHANHAI_REUSE_PORT \
    SHANHAI_SHUTDOWN_TIMEOUT_MS
  export TASKS_TOKEN="$1" TASKS_DB="$2" SHANHAI_PORT="$3"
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
reject 'TASKS_DB cannot be empty' "$fixture_token" '' 8080 --check-config
reject 'usage: tasks [--check-config]' "$fixture_token" "$fixture_db" 8080 --check-confgi
reject 'unable to open database file' "$fixture_token" "$fixture_db" 8080
[ ! -e "$tmp/absent-parent" ] || fail 'check-config touched the database directory'
printf '%s\n' 'Generated Tasks configuration preflight and errors passed.'
