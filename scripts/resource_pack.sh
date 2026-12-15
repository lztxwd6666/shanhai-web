#!/bin/sh
# Regenerate the embedded resource pack of an example.
#
# Usage: sh scripts/resource_pack.sh [--check | --allow-empty] <source-dir> <output-dir>
# Both paths are repository-relative; the wrapper only forwards arguments.
set -e
exec moon run ./scripts/resource_pack --target native -- "$@"
