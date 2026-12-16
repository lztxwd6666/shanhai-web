#!/bin/sh
# Compile and run the SQLite adapter and its standalone C harness with
# AddressSanitizer. The dynamically loaded SQLite library and the MoonBit
# runtime are not instrumented by this check.
#
#   sh scripts/asan/run.sh
set -eu
CDPATH= cd -- "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-asan.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Instrument each source at compile time, not just the final link.
set -- -fsanitize=address -fno-omit-frame-pointer -g
cc "$@" -c db/sqlite_adapter.c -o "$tmp/sqlite_adapter.o"
cc "$@" scripts/asan/harness.c "$tmp/sqlite_adapter.o" -ldl -lpthread -o "$tmp/harness"
ASAN_OPTIONS="detect_leaks=0:abort_on_error=1" "$tmp/harness"
