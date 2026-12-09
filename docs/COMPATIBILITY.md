# Compatibility and versioning

Shanhai is at 1.0. This file says what that promise covers, so users can decide
whether to depend on it and what a release costs them.

## Version policy

`1.x.y`:

- **`x` (minor) may add, not break.** New APIs and behavior belong in a minor
  release. A change a reasonable user could observe is a minor bump, not a
  patch; a breaking change requires a major bump.
- **`y` (patch) never breaks.** Behavior fixes only.
- **Deprecations** get a `deprecated` shim for at least one minor release
  before removal, and a `### Breaking` section in the `CHANGELOG` when a major
  bump lands.

## Stability by package

Not every package is equally stable. A user should know which parts are safe to
build on.

| Package | Stability | Notes |
|---|---|---|
| `http` | high | Wire formats are fixed by RFCs; the API is small and settled. |
| `router` | high | Pattern syntax follows actix-web; precedence is documented. Paths are matched on a canonical (percent-decoded once) form. |
| `util` | medium | Small helpers; SHA-1/HMAC are protocol-driven and stable. |
| `web` | **medium** | The framework layer is where the API will still move. |
| `server` | medium | The driver works; timeouts and graceful shutdown will add API. |
| `server/tls` | **experimental** | A hand-rolled OpenSSL binding; expect the `Conn` API to change. |
| `files`, `ws`, `sse`, `middleware`, `observe` | medium | Feature-complete for Phase 1; extension points will be added. |
| `db` | medium | SQLite (`dlopen`), PostgreSQL (wire protocol v3), and MySQL/MariaDB (`dlopen`'d `libmariadb`); the `Value` model is stable. |
| `db/postgres`, `db/mysql`, `redis`, `cache`, `storage`, `template`, `client`, `quic`, `http2` | medium | Shipped and tested; extension points and protocol edge cases will add API. |

## Behavior changes in 1.0.x

These are observable and intentional; they close routing and framing defects
that let one resource be reached by two spellings.

- **Routing sees a canonical path.** Each path segment is percent-decoded once
  (only unreserved characters; `%2F` stays encoded). `/users/%6De` and
  `/users/me` name the same static route, so a guard attached to a static route
  is no longer skippable by encoding.
- **Malformed targets are 400, not 404.** An invalid escape, invalid UTF-8, a
  dot segment (`%2e%2e` included), or a NUL/control byte in the target is a
  client error. A dynamic capture that decodes to `/` or `\` is also a 400.
- **`405 Allow`** lists `HEAD` (when `GET` is present) and `OPTIONS`.
- **An explicit `OPTIONS` route** keeps its status, headers, and body; the
  framework no longer rewrites it to `204`.
- **Session cookies** carry `iat`/`exp` inside an HMAC-SHA256 signature; the
  previous format is rejected, so existing sessions re-authenticate.
- **Compression** leaves `206`, `no-transform`, and already-encoded bodies alone
  and emits exactly one `Content-Length`.

## Platform support

| Target | Status |
|---|---|
| `native` (linux, macos) | supported; the test suite runs here |
| `native` (windows) | not tested; the TLS binding is unix-only (`dlopen`) |
| `wasm` | pure packages compile (`http`, `http2`, `router`, `util`, `files`, `sse`, `template`, `web`); `ws` and the server are native-only |
| `js` | pure packages compile |
| `wasm` | not tested |

`--target all` in CI covers `native` and `wasm` only, because the async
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
provides elsewhere (templates, auth, a macro-driven ORM) must be built here, and
the roadmap sequences them. The `db.Table` / `db/postgres.PgTable` typed CRUD
layer covers the common per-table operations without being an ORM.

If you are building a package that depends on Shanhai:

- Depend on a minor range (`1.0`), not an exact version.
- Treat `web` as moving; pin exactly if you need stability.
- The `http` types are the safest public contract to build on.
