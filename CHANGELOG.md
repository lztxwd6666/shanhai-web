# Changelog

All notable changes to Shanhai are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/), and versions follow SemVer.

## 0.1.0 — initial release

The first usable release: a complete HTTP/1.1 stack, a framework layer, and the
batteries a service needs to run behind TLS.

### `http`

- Methods, statuses with canonical reason phrases, versions.
- Case-insensitive, order-preserving header map with duplicate support.
- Request-head parser with configurable head/field/line limits.
- Body framing (length, chunked, close-delimited) with smuggling-ambiguous
  framing rejected.
- Chunked encode/decode.
- HTTP-date parse (IMF-fixdate, RFC 850, asctime) and format.
- Percent decoding, query parsing, and path/query encoding.

### `router`

- Pattern compiler: static, `{name}`, `{name:*}`.
- Route table with actix-web precedence: static first, then longest static
  prefix, then registration order.

### `util`

- Clock, crypto-strength random bytes and tokens.
- SHA-1 and HMAC-SHA1 with constant-time comparison.
- ASCII case folding.
- Request-scoped string extensions.

### `web`

- `App`, `Route`, `Service`, middleware `Layer`, `HttpError`, `Response`.
- Extractors: path params, query, JSON, raw body, headers.
- Guard trait with `MethodGuard`, `HeaderGuard`, `HostGuard`, and
  `Any`/`All`/`Not` combinators.

### `server`

- Async TCP accept loop with keep-alive and pipelining.
- Connection driver with head/body limits and 400/431/413 responses.

### `server/tls`

- A self-contained OpenSSL binding driven by memory BIOs, resolved with
  `dlopen` at first use.
- `run_tls` for HTTPS; verified end to end against `curl` over TLS 1.3.

### `files`

- Static serving with ranges, ETags, `Last-Modified`, directory index files and
  listings, MIME lookup, and traversal protection.

### `ws`

- RFC 6455 frame codec, handshake validation and accept-key computation,
  fragmented-message assembly, ping/pong, and close.

### `sse`

- Event framing and a streaming writer.

### `middleware`

- Access logging, CORS, gzip negotiation, signed-cookie sessions.

### `observe`

- Metrics registry with Prometheus text rendering and a metrics middleware.

### `db`

- SQLite driver: `dlopen`-based binding (no headers, no `-lsqlite3`), prepared
  statements, one portable `Value` type, and `transaction` with `errdefer`
  rollback.
- PostgreSQL, MySQL/MariaDB, and Redis are designed in `docs/DATABASE.md` and
  planned as roadmap Phase 6.

### Examples

- `examples/hello`, `examples/https`, `examples/middleware`.
