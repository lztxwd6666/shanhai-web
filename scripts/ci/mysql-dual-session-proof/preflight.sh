#!/usr/bin/env bash
# In a private disposable copy, as the very UID that will compile and run it.
set -euo pipefail
umask 077
source_dir=$1 work=$2 lib=$3
cd "$source_dir"
test "$(id -u)" -ne 0
test -z "${SHANHAI_PREPARED_FIXTURE_SOCKET:-}"
test -z "${SHANHAI_PREPARED_FIXTURE_PROVIDER:-}"
test -d "$work" && test -w "$work" && test -r "$lib"
mkdir -p "$HOME"
test ! -e db/mysql/prepared_fixture_test.mbt
install -m 0600 db/mysql/experimental/prepared_fixture_test.mbt.in db/mysql/prepared_fixture_test.mbt
test "$(stat -c '%u:%a' db/mysql/prepared_fixture_test.mbt)" = "$(id -u):600"
test -r db/mysql/prepared_fixture_test.mbt
sed -i '1i#define SHANHAI_MARIADB_PREPARED_FIXTURE' db/mysql/mysql_adapter.c
cc -std=c11 -Wall -Wextra -Werror db/mysql/mysql_adapter.c \
  db/mysql/experimental/provider_check.c -ldl -o "$work/provider-check"
"$work/provider-check" "$lib"
fixture=db/mysql/prepared_fixture_test.mbt
moon test "$fixture" --target native --frozen --deny-warn --outline > "$work/outline.log"
cat "$work/outline.log"
grep -Fq 'held prepared adapter requires explicit fixture' "$work/outline.log"
grep -Fq 'held prepared adapter committed dual session' "$work/outline.log"
moon test "$fixture" --target native --frozen --deny-warn --build-only
moon test "$fixture" --target native --frozen --deny-warn \
  --filter 'held prepared adapter requires explicit fixture' | tee "$work/preflight-test.log"
grep -Fx 'PASS: held prepared adapter no-connect preflight' "$work/preflight-test.log"
grep -Fx 'Total tests: 1, passed: 1, failed: 0.' "$work/preflight-test.log"
printf 'PASS: same UID, exact provider, test discovery, native link, no-connect check\n'
