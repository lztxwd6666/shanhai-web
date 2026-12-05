#!/bin/sh
# Build the DoS smoke target, run the adversarial harness, and clean up.
#
# Requires python3 (no third-party modules). The server binary is built into a
# temporary directory under _build/ and removed on exit, so the working tree
# stays clean.
set -e
cd "$(dirname "$0")/../.."

BIN_DIR=_build/smoke
rm -rf "$BIN_DIR"
mkdir -p "$BIN_DIR"
# The trap must fire even on success: `exec` would replace this shell and skip
# it, so the binary is launched as a child instead.
trap 'rm -rf "$BIN_DIR"' EXIT INT TERM

moon build examples/hello --target native --release --target-dir "$BIN_DIR"/target >/dev/null
BIN="$BIN_DIR/target/native/release/build/examples/hello/hello.exe"
[ -x "$BIN" ] || BIN=$(find "$BIN_DIR" -name 'hello*' -type f -perm -u+x | head -1)
[ -x "$BIN" ] || { echo "could not find the built server binary" >&2; exit 1; }

python3 scripts/load/smoke.py --binary "$BIN"
