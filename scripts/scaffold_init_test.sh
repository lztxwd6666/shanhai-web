#!/bin/sh
# Exercise the minimal starter using a local Moon stub; no toolchain needed.
set -eu
unset CDPATH
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-scaffold-init.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

mkdir "$tmp/bin" "$tmp/staging"
export TMPDIR="$tmp/staging"
export MOON_CALLS="$tmp/calls"
export PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/moon" <<'MOON'
#!/bin/sh
set -eu
[ "$#" -eq 4 ] && [ "$1" = work ] && [ "$2" = init ] && [ "$3" = . ]
printf 'called\n' >> "$MOON_CALLS"
if [ "$MOON_RESULT" = fail ]; then
  printf '%s\n' 'stub: workspace initialization failed' >&2
  exit 71
fi
printf 'members = [".", "%s"]\n' "$4" > moon.work
MOON
chmod +x "$tmp/bin/moon"

target=$tmp/app
run() {
  MOON_RESULT="$1" sh scripts/new-project.sh "$target" my/service
}
fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

status=0
run fail > "$tmp/failure.log" 2>&1 || status=$?
[ "$status" -eq 71 ] || fail "expected Moon exit 71, got $status"
[ ! -e "$target" ] && [ ! -L "$target" ] || fail 'failed init left a destination'
[ -z "$(ls -A "$TMPDIR")" ] || fail 'failed init left private staging'

run success
for file in moon.mod moon.pkg moon.work main.mbt README.md .gitignore; do
  [ -f "$target/$file" ] || fail "retry did not publish $file"
done
[ -z "$(ls -A "$TMPDIR")" ] || fail 'retry left private staging'

target=$tmp/existing
mkdir "$target"
printf 'keep me\n' > "$target/sentinel"
status=0
run success > "$tmp/existing.log" 2>&1 || status=$?
[ "$status" -ne 0 ] || fail 'starter accepted an existing destination'
[ "$(cat "$target/sentinel")" = 'keep me' ] || fail 'existing sentinel changed'
[ "$(ls -A "$target")" = sentinel ] || fail 'starter modified existing destination'
[ "$(wc -l < "$MOON_CALLS")" -eq 2 ] || fail 'starter invoked Moon for existing target'
printf '%s\n' 'Scaffold initialization failure, retry, and existing destination checks passed.'
