#!/bin/sh
# Create a new Shanhai service from the template in scripts/scaffold/.
#
# Usage:
#   scripts/new-project.sh <dir> <module-name>
#
# Example:
#   scripts/new-project.sh ../my-service my/service
#
# <module-name> is the mooncakes.io module name (<publisher>/<module>), which is
# also what `moon.mod` records. The generated project depends on this Shanhai
# checkout through a `moon.work` workspace entry, so `moon check` runs with no
# registry step and no network access.
set -eu

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <dir> <module-name>" >&2
  echo "example: $0 ../my-service my/service" >&2
  exit 2
fi

dir=$1
module_name=$2
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
template_dir=$script_dir/scaffold
# The Shanhai module root is the directory above scripts/.
shanhai_root=$(CDPATH= cd -- "$script_dir/.." && pwd)

case $module_name in
  */*) ;;
  *)
    echo "error: module name must look like <publisher>/<module>, got '$module_name'" >&2
    exit 2
    ;;
esac

if [ -e "$dir" ]; then
  echo "error: '$dir' already exists" >&2
  exit 1
fi

mkdir -p "$dir"

# Copy the template, rewriting {{NAME}} as we go. Templates carry a `.template`
# suffix so a MoonBit build never treats scripts/scaffold/ as its own package.
cp "$template_dir/moon.pkg.template" "$dir/moon.pkg"
cp "$template_dir/main.mbt.template" "$dir/main.mbt"
cp "$template_dir/README.md.template" "$dir/README.mbt.md"
cp "$template_dir/moon.mod.template" "$dir/moon.mod"
sed -i.bak "s|{{NAME}}|$module_name|g" "$dir/main.mbt" "$dir/README.mbt.md" "$dir/moon.mod"
rm -f "$dir/README.mbt.md.bak" "$dir/main.mbt.bak" "$dir/moon.mod.bak"

# Point the generated project at this checkout. `moon.work` is read before
# `moon.mod`, so listing both the new project and Shanhai here is what makes the
# import resolve.
cat > "$dir/moon.work" <<EOF
members = [
  ".",
  "$shanhai_root",
]
EOF

echo "created $dir (module $module_name)"
echo "next:"
echo "  cd $dir"
echo "  moon check --target native"
echo "  moon run . --target native"
