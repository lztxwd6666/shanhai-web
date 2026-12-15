#!/bin/sh
# End-to-end HTTP/2 check with independent clients.
#
# Builds hello (plaintext), https (TLS + ALPN), and h2 (multiple streams) in
# a throwaway target directory, then runs the independent client checks. The
# build directory is removed on exit.
#
# Requires python3 with the `h2` package (pip install h2) and curl with HTTP/2.
set -e
cd "$(dirname "$0")/../.."

BIN_DIR=_build/h2smoke
rm -rf "$BIN_DIR"
mkdir -p "$BIN_DIR"
# The trap must fire even on success: the python script is a child, not an exec.
trap 'rm -rf "$BIN_DIR"' EXIT INT TERM

TARGET="$BIN_DIR/target"
for example in hello https h2; do
  moon build "examples/$example" --target native --release --target-dir "$TARGET" >/dev/null
done

HELLO="$TARGET/native/release/build/examples/hello/hello.exe"
HTTPS="$TARGET/native/release/build/examples/https/https.exe"
MULTI="$TARGET/native/release/build/examples/h2/h2.exe"
for f in "$HELLO" "$HTTPS" "$MULTI"; do
  [ -x "$f" ] || { echo "missing build output: $f" >&2; exit 1; }
done

python3 scripts/load/http2_smoke.py --h2c-binary "$HELLO" --https-binary "$HTTPS"
python3 scripts/load/h2_concurrency.py --binary "$MULTI"
