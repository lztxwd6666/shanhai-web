#!/bin/sh
# One argument: the Tasks API from a full source checkout. Two: the minimal
# service, built without Python or SQLite. No registry lookup is needed.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -eq 1 ] && [ "$1" != "--help" ] && [ "$1" != "-h" ]; then
  exec python3 "$script_dir/new.py" "$1"
fi
if [ "$#" -ne 2 ]; then
  echo "usage: $0 <dir> [<publisher>/<module>]" >&2
  echo "  $0 ../my-api                     # Tasks API (full source checkout required)" >&2
  echo "  $0 ../my-service my/service      # minimal HTTP service" >&2
  case "${1:-}" in -h|--help) exit 0 ;; esac
  exit 2
fi

dir=$1
module_name=$2
template_dir=$script_dir/scaffold
shanhai_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)

# Validate both pieces before substituting into MoonBit strings or sed.
case $module_name in
  *[!a-zA-Z0-9_/-]*|*/*/*|/*|*/) valid=no ;;
  */*) valid=yes ;;
  *) valid=no ;;
esac
if [ "$valid" = no ] || [ "$module_name" = "lztxwd6666/shanhai-web" ]; then
  echo "error: expected a distinct module name such as my/service" >&2
  exit 2
fi

version=$(sed -n 's/^version = "\([^"]*\)"$/\1/p' "$shanhai_root/moon.mod")
if [ -z "$version" ] || ! command -v moon >/dev/null; then
  echo "error: need a Shanhai checkout and the MoonBit toolchain" >&2
  exit 1
fi

# Refuse existing destinations before invoking Moon. The final mkdir also
# rejects a path created while the workspace is being prepared.
if [ -e "$dir" ] || [ -L "$dir" ]; then
  echo "error: cannot create '$dir'; choose a new directory" >&2
  exit 1
fi

# Moon writes the app member as "." and the supplied framework path as an
# absolute member. Initialize privately so failure leaves the target alone.
stage=$(mktemp -d "${TMPDIR:-/tmp}/shanhai-starter.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
for file in moon.pkg main.mbt README.md moon.mod; do
  sed -e "s|{{NAME}}|$module_name|g" -e "s|{{VERSION}}|$version|g" \
    "$template_dir/$file.template" > "$stage/$file"
done
printf '_build/\n.mooncakes/\n' > "$stage/.gitignore"
(
  CDPATH= cd -- "$stage" && moon work init . "$shanhai_root"
) || {
  status=$?
  echo "error: could not initialize the Moon workspace; no project files published" >&2
  exit "$status"
}
if [ ! -f "$stage/moon.work" ] || [ -L "$stage/moon.work" ]; then
  echo "error: Moon did not write a workspace file; no project files published" >&2
  exit 1
fi

parent=$(dirname -- "$dir")
mkdir -p -- "$parent"
app_parent=$(CDPATH= cd -- "$parent" && pwd -P)
# Keep siblings portable, leaving other layouts and names needing escaping
# to Moon. Compare against the final project's parent, not the staging path.
if [ "$app_parent" = "${shanhai_root%/*}" ]; then
  name=${shanhai_root##*/}
  case $name in
    *\"*|*\\*|*[[:cntrl:]]*) ;;
    *) printf 'members = [".", "../%s"]\n' "$name" > "$stage/moon.work" ;;
  esac
fi

if ! mkdir -- "$dir"; then
  echo "error: cannot create '$dir'; choose a new directory" >&2
  exit 1
fi
cp -- "$stage/moon.pkg" "$stage/main.mbt" "$stage/README.md" \
  "$stage/moon.mod" "$stage/.gitignore" "$stage/moon.work" "$dir/"

echo "created $dir (module $module_name)"
echo "from that directory:"
echo "  moon check . --target native"
echo "  moon run . --target native"
