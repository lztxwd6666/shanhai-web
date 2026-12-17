#!/bin/sh
# Bridge systemd's credential and state directory to the Tasks starter.
set -eu

if [ "$#" -ne 1 ]; then
  printf '%s\n' 'usage: start.sh <tasks executable>' >&2
  exit 2
fi

: "${CREDENTIALS_DIRECTORY:?missing systemd credential directory}"
: "${STATE_DIRECTORY:?missing systemd state directory}"

token=$(cat "$CREDENTIALS_DIRECTORY/tasks-token") || {
  printf '%s\n' 'cannot read the Tasks credential' >&2
  exit 1
}
case $token in
  *[!0123456789abcdefABCDEF]*)
    printf '%s\n' 'the Tasks credential must contain 64 hex characters' >&2
    exit 1
    ;;
esac
if [ "${#token}" -ne 64 ]; then
  printf '%s\n' 'the Tasks credential must contain 64 hex characters' >&2
  exit 1
fi

export TASKS_TOKEN="$token"
export TASKS_DB="$STATE_DIRECTORY/tasks.sqlite3"
exec "$1"
