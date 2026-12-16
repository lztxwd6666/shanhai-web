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
if [ "$valid" = no ] || [ "$module_name" = "shanhai/shanhai" ]; then
  echo "error: expected a distinct module name such as my/service" >&2
  exit 2
fi

version=$(sed -n 's/^version = "\([^"]*\)"$/\1/p' "$shanhai_root/moon.mod")
if [ -z "$version" ] || ! command -v moon >/dev/null; then
  echo "error: need a Shanhai checkout and the MoonBit toolchain" >&2
  exit 1
fi

# Create the last component exclusively, even if the path is a dangling link.
mkdir -p -- "$(dirname -- "$dir")"
if ! mkdir -- "$dir"; then
  echo "error: cannot create '$dir'; choose a new directory" >&2
  exit 1
fi
for file in moon.pkg main.mbt README.md moon.mod; do
  sed -e "s|{{NAME}}|$module_name|g" -e "s|{{VERSION}}|$version|g" \
    "$template_dir/$file.template" > "$dir/$file"
done
printf '_build/\n.mooncakes/\n' > "$dir/.gitignore"
(
  CDPATH= cd -- "$dir"
  moon work init . "$shanhai_root"
  # Moon expands even ../shanhai-web to an absolute path. Keep siblings
  # portable, leaving other layouts and names needing escaping to Moon.
  app=$(pwd -P)
  if [ -f moon.work ] && [ "${app%/*}" = "${shanhai_root%/*}" ]; then
    name=${shanhai_root##*/}
    case $name in
      *\"*|*\\*|*[[:cntrl:]]*) ;;
      *) printf 'members = [".", "../%s"]\n' "$name" > moon.work ;;
    esac
  fi
)

echo "created $dir (module $module_name)"
echo "from that directory:"
echo "  moon check . --target native"
echo "  moon run . --target native"
