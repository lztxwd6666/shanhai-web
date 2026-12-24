# Shanhai Engineering Conventions

These rules are fixed at the start of the project and apply to every package,
example, and pull request. They exist so the repository stays readable after
hundreds of commits by many contributors.

## 1. One package = one concern, directory-named

- MoonBit identifies a package by its directory name. `router/` is package
  `lztxwd6666/shanhai-web/router`; there are no file-type folders.
- Files stay small: target 200–400 lines, hard cap 800. A file past the cap
  splits by responsibility (`parse.mbt`, `match.mbt`, `error.mbt`).
- Packages target 1,200 lines and cap at 3,000. A package past the cap splits
  into a sibling package along its public types (e.g. `http` -> `http/body`),
  not by line arithmetic.
- A package's README lists every public type, so the split is visible to users.

## 2. Layering is one-directional

```
core types  <-  codecs  <-  server  <-  framework  <-  extras
                                     <-  db / cache (data access)
```

- `http/` defines the wire types (`Request`, `Response`, headers, status).
  It depends on nothing in Shanhai except `core/`.
- Pure packages do not use I/O, async, globals or sockets. Declare targets
  explicitly in each `moon.pkg`: a pure package is not automatically supported
  on every backend. Record verified targets in the
  [platform support matrix](docs/COMPATIBILITY.md#platform-support).
- `server/` is the only package allowed to touch `@async/socket`.
- `web/` (framework layer) builds on `http/` + `router/` and never opens a
  socket itself; it consumes a `Service` and a connection loop.
- Extras (`files/`, `ws/`, `sse/`, `middleware/`, `observability/`) may depend
  on `web/`, never the reverse.

A package import that points "up" the ladder is a review blocker.

## 3. Third-party code is forbidden

Every Shanhai package is implemented in this repository. The only allowed
dependency is the MoonBit standard library (`moonbitlang/core`).

- No `moon add <third-party>` without an accepted design proposal.
- If the standard library lacks something, build it in Shanhai and upstream it
  later; never vendor a dependency to save a day.
- Other web frameworks may be read as references for **behavior**, never
  copied as code.

## 4. Style

- Run `moon fmt` before every commit. `moon fmt --check` must pass in CI.
- Blocks are separated by `///|`. Doc comments (`///|` + prose) are required on
  every `pub` definition.
- Public API names use `Snake_case` for types (`HttpRequest`) and
  `snake_case` for functions (`parse_header`). Methods are grouped on their
  type with `Type::method`.
- Prefer `match` over chains of `if`. Use `guard` for early exits.
- Never `panic()` on peer input. Anything a client can send produces a typed
  error, which the framework maps to a status code.

## 5. Errors

- One `suberror` per boundary: `ParseError`, `RouteError`, `ExtractError`,
  `HttpError`.
- Errors carry data, not sentences: `TooLarge(limit~, got~)` beats
  `TooLarge("body was 17 bytes")`.
- The framework has exactly one conversion point from any error to a response:
  `Response::from_error`. Everything else propagates.
- Internal invariants may `abort()`; user input may not.

## 6. Tests

- Every package ships blackbox tests (`*_test.mbt`) and, where private
  internals matter, whitebox tests (`*_wbtest.mbt`).
- Target: 80% line coverage per package (`moon coverage analyze`).
- **Enforced:** CI fails when any package drops more than 0.5 percentage
  points below `scripts/ci/coverage-baseline.txt`. A flat 80% is not
  enforceable for packages that bind an external library or need a live
  server (`quic` 8%, `db/mysql` 17%, `server/tls` 33%, `db/postgres` 41%);
  a gate that is permanently red gets ignored. Raise a package's baseline
  when you raise its coverage:
  `python3 scripts/ci/coverage_gate.py <report> --write-baseline`.
- **Also enforced for `http`, `router`, `validation`, and `web`:** at
  least 80% of MoonBit's instrumented coverage points and the per-package
  minimum point totals in `scripts/ci/coverage-absolute.txt`. This gate
  reads the complete native report from the same instrumentation. Missing
  or reduced instrumentation fails rather than counting as a pass. A
  deliberate reduction in points requires a reviewed change to that
  package's denominator floor, not an automatic baseline refresh.
- Wire-format tests are byte-exact: assert on the serialized request/response,
  not only on the parsed struct.
- Fuzz-ish tests (random chunking, truncated input, duplicate headers) are
  required for every parser.
- `moon test --target native` must pass; `moon check --target wasm --deny-warn`
  must stay clean for the [supported Wasm libraries](docs/COMPATIBILITY.md#platform-support).
  `moon test --target wasm` runs their tests. Async code such as the in-process
  cache can run on the MoonBit Wasm runtime; socket transports are native-only.
- Every example under `examples/` must pass
  `moon check <example> --target native --deny-warn`. `examples/` is in
  `.moonignore` so the test runner never executes a port-binding `main`, which
  means a type check is the only thing standing between an example and a call
  to an API that does not exist. CI enforces it per example.

## 7. Performance discipline

- No allocation in the parse hot path beyond the output value.
- Reuse buffers across requests; never allocate per header line.
- Default limits are constants in one place per package and are documented:
  head 16 KiB / 100 fields, header line 8 KiB, body 2 MiB default. A request
  target is bounded by the head limit; there is no separate URL or path byte
  cap today.
- Benchmark every pure codec with `moon bench` before claiming it is done.

## 8. Security defaults

- Every request has a deadline; every body has a size cap; every header count
  has a cap.
- Never log request bodies, cookies, or Authorization values at default level.
- Path handling for static files resolves and then checks containment; no string
  prefix checks.
- Cookies are signed (HMAC-SHA256) when used for sessions; plain cookies are
  explicitly marked insecure.
- Security-sensitive changes require a `security-review` skill pass.

## 9. Repository hygiene

- Commit messages: `type: description` (feat, fix, refactor, docs, test, chore,
  perf, ci).
- One logical change per commit. Generated `.mbti` files are committed with the
  code that changed them.
- `CHANGELOG.md` gets an entry for every user-visible change.
- Document runnable examples in `README.mbt.md` for libraries and `README.md`
  for executable packages. `moon doc` renders both, but MoonBit treats
  `.mbt.md` as blackbox test input, which is deprecated for executables.

## 10. API stability

- Before 1.0, `0.x` minor bumps may break. Every break is recorded in
  `CHANGELOG.md` with a migration note.
- `#deprecated` is used for at least one minor release before removal.
- Anything marked `experimental = true` in `moon.pkg` is exempt.
