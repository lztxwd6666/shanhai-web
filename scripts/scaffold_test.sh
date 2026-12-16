#!/bin/sh
# Exercise the minimal starter without moving or building in the real checkout.
set -eu
unset CDPATH
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-scaffold.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

checkout=$tmp/before/shanhai-web
mkdir -p "$checkout/scripts"
cp moon.mod "$checkout/"
cp -R scripts/new-project.sh scripts/scaffold "$checkout/scripts/"
for pkg in http http2 quic router server server/tls util validation web; do
  mkdir -p "$checkout/$pkg"
  cp "$pkg"/moon.pkg "$pkg"/*.mbt "$checkout/$pkg/"
done

check() {
  moon -C "$1" check . --target native --frozen --deny-warn
}

(
  cd "$checkout"
  sh scripts/new-project.sh ../my-service my/service
  sh scripts/new-project.sh ../../apps/other my/other
)
check "$tmp/before/my-service"

# A non-sibling can still move independently of the checkout.
mv "$tmp/apps/other" "$tmp/other"
check "$tmp/other"

# Move both siblings, including the generated moon.work, without editing it.
mv "$tmp/before" "$tmp/after"
check "$tmp/after/my-service"
