# resource_demo

The example serves files under `/assets` from a pack compiled into the
executable. Only the build and verification steps below need the source
directory. Run the commands from the repository root.

## Verify the checked-in pack

```sh
moon run examples/resource_demo --target native -- verify
```

A fresh checkout reports `verified 3 assets`. Verification compares the paths
and bytes of every visible file with the compiled pack. A newly added,
removed, or modified file makes it exit nonzero and name the affected path.
Like the generator, verification skips hidden files and directories and
rejects visible symbolic links instead of following them.

To check that the generated source itself matches the generator, without
rewriting any files:

```sh
sh scripts/resource_pack.sh --check examples/resource_demo/assets examples/resource_demo
```

This compares the canonical generated sources and reports a missing, stale,
or unexpected generated filename. Matching a filename does not establish file
ownership. Other files are ignored; nothing is rewritten. This option cannot
be combined with `--allow-empty`. Use normal regeneration to update a pack.

## Regenerate after editing the assets

Add or edit files in `examples/resource_demo/assets`, then run:

```sh
sh scripts/resource_pack.sh examples/resource_demo/assets examples/resource_demo
moon fmt examples/resource_demo
moon run examples/resource_demo --target native -- verify
```

If you intentionally removed the last visible asset, keep the source
directory and generate the empty pack into a new repository-relative
directory. `--allow-empty` does not replace the old pack.

The commands below are only for the unchanged, checked-in `resource_demo`
pack, which has exactly the two generated files named here. For a custom
regenerated pack, identify its previous generator outputs before moving
anything; do not move files just because their names look generated.

```sh
(
  set -e
  aggregate=examples/resource_demo/generated.mbt
  shard=examples/resource_demo/generated_00.mbt
  if [ ! -f "$aggregate" ] || [ ! -f "$shard" ] ||
     ! git diff --quiet HEAD -- "$aggregate" "$shard"; then
    printf '%s\n' 'Expected both unchanged checked-in pack files; nothing moved.' >&2
    exit 1
  fi
  work=$(mktemp -d resource-empty.XXXXXX)
  mkdir "$work/empty-pack" "$work/previous"
  sh scripts/resource_pack.sh --allow-empty examples/resource_demo/assets "$work/empty-pack"
  mv "$aggregate" "$shard" "$work/previous/"
  cp "$work/empty-pack/generated.mbt" "$aggregate"
  moon fmt examples/resource_demo
  moon run examples/resource_demo --target native -- verify
  printf 'Previous pack files: %s\n' "$work/previous"
)
```

The verifier reports `verified 0 assets`. Keep the previous pack files until
you've verified the replacement. Without `--allow-empty`, the generator
still rejects an empty source.

## Serve the embedded assets

```sh
moon run examples/resource_demo --target native
```

In another terminal, request one of the embedded files:

```sh
curl -fsS http://127.0.0.1:8080/assets/app.css
```

The server prints the pack digest at startup. Use `SHANHAI_PORT` to change
the default port and update the curl URL to match. A path not present in the
compiled pack returns `404`.

## Verify conditional ranges over HTTP/1.1

```sh
moon build examples/resource_demo --target native --frozen --deny-warn
python3 -B examples/resource_demo/check_if_range.py \
  _build/native/debug/build/examples/resource_demo/resource_demo.exe
```

The Python standard-library client starts and stops the native demo on its
own IPv4 loopback port. It reads the full CSS asset and its strong ETag, then
checks that a matching `If-Range` returns exactly bytes 0–3 as `206`, while a
valid nonmatching tag returns the full asset as `200` without
`Content-Range`. This verifies the embedded pack, not disk-backed serving
or the Shanhai HTTP client.

Run the verification regression tests with:

```sh
moon test examples/resource_demo --target native
```


To verify startup configuration without opening a listener:

```sh
status=0
SHANHAI_PORT=not-a-port moon run examples/resource_demo --target native || status=$?
test "$status" -eq 1
```

Expect the diagnostic `bad configuration: SHANHAI_PORT is not a number: not-a-port`.

## Verify the single-executable deployment

```sh
moon build examples/resource_demo --target native --release --frozen --deny-warn
python3 -B examples/resource_demo/verify_deploy.py \
  _build/native/release/build/examples/resource_demo/resource_demo.exe
```

The check copies only the native executable into an otherwise empty temporary
directory and launches it there on IPv4 loopback. Python's independent HTTP
client requests the demo's HTML, CSS and binary asset and compares status,
media type, length and exact bytes against the checked-in originals. The
originals are inputs to the verifier, not copied into the deployment directory.
The check terminates the worker and deletes the temporary directory.
This checks asset delivery without shipping an asset directory, not portability
across distributions or freedom from system libraries.
