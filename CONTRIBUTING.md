# Contributing

## Before you start

Read [CONVENTIONS.md](CONVENTIONS.md). It is short and it is enforced.

The one rule that surprises people: **no third-party MoonBit packages.** Shanhai
implements its own codecs on top of `moonbitlang/core` and the toolchain runtime.
If the standard library is missing something, build it here and propose
upstreaming it separately.

## Workflow

1. **Research first.** Before writing a new package or a new protocol behavior,
   check whether the standard library or the toolchain runtime already solves it.
   Record what you found in the pull request.
2. **Plan.** For anything larger than a bug fix, open an issue with the design:
   the data model, the error model, the limits, and how it will be tested.
3. **TDD.** Write the failing test first — for a parser, a byte-exact one; for a
   server behavior, a scripted-transport one.
4. **Implement** to the conventions: files under 800 lines, doc comment on every
   `pub`, no `panic()` on peer input.
5. **Verify** locally. Run native checks on Linux as required by the
   [platform support policy](docs/COMPATIBILITY.md#platform-support):

```bash
moon fmt --check
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test  --target native
moon test  --target native --release
sh scripts/benchmark.sh     # if you touched a codec or the router
```

6. **Pull request.** Describe the behavior change, not the diff. Include the new
   test names, and any benchmark delta. Breaking changes need a migration note
   in the PR body.

For local application development, see [Inspect local development inputs](docs/DEVELOPMENT-LOOP.md).

## What gets a change rejected

- A new dependency.
- A parser change without a truncation test or a byte-exact test.
- A doc comment that describes behavior the code does not have.
- A performance claim without a benchmark.
- Silent error swallowing (`catch { _ => () }` outside cleanup paths).

## Package checklist

A new package needs, at minimum:

- `moon.pkg` with `supported_targets` if it is native-only,
- `README.mbt.md` with a runnable example (use `README.md` for executables),
- blackbox tests (and whitebox tests where private internals matter),
- a row in the README package table,
- a `CHANGELOG.md` entry.
