#!/bin/sh
# Throughput baselines for the Shanhai codecs and router.
#
# Run from anywhere; it changes to the repository root first. Numbers are for
# native release builds — debug builds are ~5x slower and must not be quoted.
set -e
cd "$(dirname "$0")/.."
exec moon run scripts/bench_harness --target native --release
