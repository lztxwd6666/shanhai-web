#!/bin/sh
# Build the C adapters into their .a archives, then link scripts/asan/harness.c
# against them with AddressSanitizer and run it. A memory error in the
# hand-written FFI (dlopen'd SQLite, OpenSSL, zlib, quiche, libmariadb) shows
# up here even though the MoonBit runtime itself is not ASAN-instrumented.
#
#   sh scripts/asan/run.sh
set -eu
cd "$(dirname "$0")/../.."

SAN="-fsanitize=address -fno-omit-frame-pointer -g"
export ASAN_OPTIONS="detect_leaks=0:abort_on_error=1"

# Build the archives the harness links against. `moon test` produces debug
# archives under _build/native/debug/test/.
moon build db --target native >/dev/null 2>&1 || true
moon test db --target native --no-parallelize >/dev/null 2>&1 || true

ARCHIVE="_build/native/debug/test/db/libdb.a"
if [ ! -f "$ARCHIVE" ]; then
  echo "no $ARCHIVE — run 'moon test db --target native' first" >&2
  exit 1
fi

OUT="${TMPDIR:-/tmp}/shanhai_asan_harness"
cc $SAN scripts/asan/harness.c "$ARCHIVE" -ldl -lpthread -o "$OUT"
"$OUT"
echo "asan: all harnesses passed"
