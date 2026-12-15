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

## Regenerate after editing the assets

Add or edit files in `examples/resource_demo/assets`, then run:

```sh
sh scripts/resource_pack.sh examples/resource_demo/assets examples/resource_demo
moon fmt examples/resource_demo
moon run examples/resource_demo --target native -- verify
```

If you intentionally removed the last visible asset, use `--allow-empty`
before the two directory arguments and choose a new, empty output directory.
This mode requires an empty source inventory and creates a fresh
`generated.mbt`; it never removes or replaces previous output. Without the
flag, the generator still rejects an empty source.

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

Run the verification regression tests with:

```sh
moon test examples/resource_demo --target native
```
