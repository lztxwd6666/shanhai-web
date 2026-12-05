# Compatibility and versioning

Shanhai is pre-1.0. This file says exactly what that means, so users can decide
whether to depend on it and what a release costs them.

## Version policy

`0.x.y`:

- **`x` (minor) may break.** A breaking change gets a `### Breaking` section in
  the `CHANGELOG`, a migration note, and — where the change is mechanical — a
  `deprecated` shim for at least one minor release.
- **`y` (patch) never breaks.** Behavior fixes only. A behavior change that a
  reasonable user could observe is a minor bump, not a patch.

At `1.0`, the usual SemVer rules apply and the `deprecated` shim policy becomes
binding for at least one minor release before removal.

## Stability by package

Not every package is equally stable. A user should know which parts are safe to
build on.

| Package | Stability | Notes |
|---|---|---|
| `http` | high | Wire formats are fixed by RFCs; the API is small and settled. |
| `router` | high | Pattern syntax follows actix-web; precedence is documented. |
| `util` | medium | Small helpers; SHA-1/HMAC are protocol-driven and stable. |
| `web` | **medium** | The framework layer is where the API will still move. |
| `server` | medium | The driver works; timeouts and graceful shutdown will add API. |
| `server/tls` | **experimental** | A hand-rolled OpenSSL binding; expect the `Conn` API to change. |
| `files`, `ws`, `sse`, `middleware`, `observe` | medium | Feature-complete for Phase 1; extension points will be added. |
| `db` | **experimental** | SQLite only; the `Value` model is stable, the driver API is not. |

## Platform support

| Target | Status |
|---|---|
| `native` (linux, macos) | supported; the test suite runs here |
| `native` (windows) | not tested; the TLS binding is unix-only (`dlopen`) |
| `wasm-gc` | pure packages compile (`http`, `router`, `util`, `files` codecs, `ws`, `sse`); no sockets |
| `js` | pure packages compile |
| `wasm` | not tested |

`--target all` in CI covers `native` and `wasm-gc` only, because the async
runtime the server needs is native.

## MoonBit toolchain

Shanhai tracks the stable toolchain. The minimum is recorded in the README as it
is verified; a toolchain upgrade that changes behavior is treated as a breaking
change and gets a `CHANGELOG` note.

Two toolchain facts that have already shaped the API:

- Manifest files are `moon.mod` / `moon.pkg`; the JSON forms are rejected.
- `try?` was removed from the language, so error propagation is `try ... catch`.

## Ecosystem compatibility

Shanhai deliberately has no third-party dependencies, which removes the usual
"which version of what" problem. The cost is that features the ecosystem
provides elsewhere (templates, auth, ORM) must be built here, and the roadmap
sequences them.

If you are building a package that depends on Shanhai:

- Depend on a minor range (`0.1`), not an exact version.
- Treat `web` and `db` as moving; pin exactly if you need stability.
- The `http` types are the safest public contract to build on.
