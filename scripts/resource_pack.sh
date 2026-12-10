#!/bin/sh
# Regenerate the embedded resource pack of an example.
#
# Usage: sh scripts/resource_pack.sh <source-dir> <output-dir>
# Both arguments are repository-relative; the wrapper only forwards them.
set -e
exec moon run ./scripts/resource_pack --target native -- "$@"
