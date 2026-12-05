#!/bin/sh
# End-to-end HTTP/2 check with independent clients.
#
# Builds the hello (plaintext, h2c) and https (TLS + ALPN) examples into a
# throwaway directory, then runs scripts/load/http2_smoke.py against both. The
# directory is removed on exit, so the working tree stays clean.
#
# Requires python3 with the `h2` package (pip install h2) and curl with HTTP/2.
set -e
cd "$(dirname "$0")/../.."

BIN_DIR=_build/h2smoke
rm -rf "$BIN_DIR"
mkdir -p "$BIN_DIR"
# The trap must fire even on success: the python script is a child, not an exec.
trap 'rm -rf "$BIN_DIR"' EXIT INT TERM

moon build examples/hello --target native --release --target-dir "$BIN_DIR"/hello >/dev/null
moon build examples/https --target native --release --target-dir "$BIN_DIR"/https >/dev/null

HELLO="$BIN_DIR/hello/native/release/build/examples/hello/hello.exe"
HTTPS="$BIN_DIR/https/native/release/build/examples/https/https.exe"
for f in "$HELLO" "$HTTPS"; do
  [ -x "$f" ] || { echo "missing build output: $f" >&2; exit 1; }
done

python3 scripts/load/http2_smoke.py --h2c-binary "$HELLO" --https-binary "$HTTPS"
