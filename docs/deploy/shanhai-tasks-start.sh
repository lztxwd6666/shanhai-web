#!/bin/sh
# Bridge file-backed credentials and persistent state to the Tasks starter.
set -eu

# Forward only the Tasks binary's ordinary startup and config preflight
# forms. Both can select the same nonsecret profile without exposing or
# interpreting it in the credential bridge.
usage() {
  printf '%s\n' 'usage: start.sh <tasks executable> [--check-config] [--config PATH]' >&2
  exit 2
}

case "$#:${2-}" in
  1:|2:--check-config|3:--config) ;;
  4:--check-config) [ "$3" = "--config" ] || usage ;;
  *) usage ;;
esac

: "${CREDENTIALS_DIRECTORY:?missing credential directory}"
: "${STATE_DIRECTORY:?missing state directory}"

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
exec "$@"
