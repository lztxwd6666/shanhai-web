# 山海 Shanhai

![Shanhai: web framework for MoonBit](docs/assets/readme-hero.svg)

**A web framework for [MoonBit](https://www.moonbitlang.com/) — HTTP/1.0 through HTTP/3, WebSocket, SSE, TLS, SQL, Redis, S3-compatible storage, and an HTTP client, in one repository and built only on `moonbitlang/core`.**

[![Module version](https://img.shields.io/badge/version-0.4.0-blue)](CHANGELOG.md)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![Target compatibility](https://img.shields.io/badge/native%20%7C%20selected%20wasm-packages-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

**English** · [简体中文](README.zh.md) · [日本語](README.ja.md)

Shanhai (山海, "mountain and sea") is a native-first web framework written in MoonBit. The router, middleware, TLS, protocol drivers, SQL and Redis clients, object storage, observability and the HTTP client live in `lztxwd6666/shanhai-web`; nothing beyond `moonbitlang/core` is imported from outside the repository.

Two conventions run through the code. Wire formats are plain functions over bytes, so the same parser serves TCP, TLS, in-process tests and scripted transports. And the documented surface is meant to be checkable: codec tests assert bytes, protocol behavior is compared against independent clients, and coverage, performance and release checks run in CI.

## At a glance

| | |
|---|---|
| Language | MoonBit (stable toolchain) |
| MoonBit dependencies | `moonbitlang/core` only |
| Protocols | HTTP/1.0, HTTP/1.1, HTTP/2 (ALPN and h2c), HTTP/3 over QUIC, WebSocket, SSE |
| Data and storage | SQLite, PostgreSQL, MySQL/MariaDB, Redis, LRU/Redis cache, local and S3-compatible object storage |
| Native target | Linux; system libraries are loaded with `dlopen` (OpenSSL, SQLite, `libmariadb`, `libquiche`, zlib) |
| Wasm packages | `cache` (in-process LRU), `http`, `http2`, `router`, `util`, `files`, `sse`, `template`, `validation`, `web`, `testkit`, `i18n`, `resource`, `openapi` |
| Wasm-GC | [`http`, `http2`, `router`, `validation`](docs/COMPATIBILITY.md#platform-support); no socket server |
| Packages | [Stability by package](docs/COMPATIBILITY.md#stability-by-package) |
| Test results | [Check native, Wasm and live results for your commit](#test-results-by-commit) |
| Distribution | mooncakes.io `lztxwd6666/shanhai-web` · source tag / checkout · Apache-2.0 |

## Core traits

### The protocol stack lives in the repository

HTTP/1.0, HTTP/1.1, HTTP/2 with HPACK, framing and flow control (over ALPN or prior-knowledge h2c), HTTP/3 over QUIC, WebSocket with `permessage-deflate`, and SSE. Below the HTTP layer: chunked coding, HTTP-date parsing, cookies, multipart, URI handling, routing, JSON, and TLS over OpenSSL memory BIOs. The only MoonBit dependency is the standard library.

### Codecs stay separate from I/O

`http`, `router`, `http2`, `ws` and `sse` never open a socket. Drivers feed them bytes; tests feed them byte arrays, including inputs cut at every boundary, where a parser must report "incomplete" rather than a wrong value. `server.ScriptedTransport` runs the real HTTP/1.1 connection loop over an in-memory queue, and TestKit exercises an app without binding a port.

### Protocol behavior is tested against independent peers

HTTP/2 runs against curl/nghttp2 and hyper-h2; WebSocket against Python `websockets`; HTTP/3 against `aioquic` with `libquiche`; TLS against curl, Node.js and OpenSSL; the default client against a Node.js HTTP/2 server and proxy fixture. The DoS smoke test opens slow request heads, stalled bodies and idle connections against a live server, then checks that normal requests still return 200, half-requests get 408, and idle connections are closed silently.

### One typed data layer, with explicit limits

SQLite, PostgreSQL and MySQL/MariaDB share typed table declarations, CRUD semantics, transaction handlers and schema codegen. The shared `@db.Filter` builder composes SELECT/UPDATE/DELETE predicates, and all three typed table layers expose `list_filter`/`count_filter`/`update_filter`/`delete_filter`. Shared query builders add conditional aggregate counts, filtered aliased `LEFT JOIN`s and composed `UNION ALL` projections. SQLite adds generated two-integer composite-key models and explicit commit/rollback decisions inside savepoints. MySQL adds typed bindings, binary column decoding and live codegen through the shared renderer. PostgreSQL speaks wire protocol v3 with SCRAM-SHA-256, extended queries and TLS. Where a backend cannot do something in 1.x — MySQL `update_get`/`delete_get`/`insert_get_atomic`, or a migration execution runner — the boundary is documented and the API is not provided, rather than emulated. Redis, an LRU/Redis cache and local/S3-compatible storage (SigV4, multipart uploads, presigned URLs) sit alongside the SQL drivers.

### Operations and security are built in

The server carries head, body and idle deadlines, caps on body size and header count/bytes, and graceful drain for HTTP/1.x, HTTP/2 `GOAWAY` and WebSocket close 1001; HTTP/3 releases its UDP socket on shutdown. Observability includes JSON access logs, Prometheus metrics, latency histograms, W3C `traceparent` spans, and OTLP/HTTP export for metrics, traces and bounded access logs. Middleware ships for security headers (opt-in `security_headers()`), CORS, gzip, signed and server-side sessions, CSRF, Bearer and HS256 JWT auth, token-bucket and Redis fixed-window rate limits, and i18n.

### The default client multiplexes HTTP/2, while one-shot APIs stay explicit

Eligible verified HTTPS requests on `Client::send` share one HTTP/2 connection per origin and trust: stream and window limits, flow-control credit, PING, GOAWAY drain, RST_STREAM, trailers, cancellation reset, idle probing and pool cleanup. Its bounded default shapes include conditional GET/HEAD, ranges (including strong-tag `If-Range`), buffered `PATCH`/`PUT`, bodyless `DELETE`, zero-byte `POST`, and per-dispatch jar cookies. `send_h2_upload` streams request bodies with flow-control backpressure and returns an early final response without waiting for a suspended producer; `proxy_auth` sends Basic credentials only to proxy requests. `consume_sse` adds verified HTTPS to the frozen plain HTTP/1.1 `consume_sse_once` response boundary, and `consume_sse_batches` coordinates caller-confirmed finite batches. The explicit `send_https2_once`, `http2_get_once*` and forward-proxy `exchange_once*` entries remain caller-owned boundaries.

### WebSocket and SSE have owned client paths

The frozen lower-level `ws` helpers stay unchanged. An additive experimental `ws.ClientSession` owns a trusted plaintext or verified WSS connection, reassembles incoming fragments, sends bounded fragmented text/binary messages, preserves pending messages during Ping/Pong, offers ordered subprotocols, and can require stateless `permessage-deflate`.

For SSE, use `consume_sse_once` or `consume_sse` to read one response, or `consume_sse_batches` for caller-confirmed batches. To reopen the same URL automatically after a clean HTTP 200, use [`Client::subscribe_sse`](examples/sse_client/README.md#bounded-automatic-reconnect). It stops on 204, respects the response limit and total deadline, and does not retry transport failures.

## Quick start

You need the stable MoonBit toolchain and a C toolchain for the native target.
See [platform and system-library requirements](docs/COMPATIBILITY.md) for
feature-specific dependencies.

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native
```

In a second terminal:

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

### Start your own backend

**Minimal service:** generate a standalone app without Python or SQLite. Stop
the hello server before running the new one on the same port.

```sh
sh scripts/new-project.sh ../my-service my/service
cd ../my-service
moon check . --target native --frozen
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run . --target native
```

**Tasks API:** for a fuller starter with SQLite migrations, validation,
pagination, JSON logs and health probes, use
[the Tasks guide](examples/tasks/README.md). From the full source checkout,
use Python 3 and the system SQLite library to generate and run it. Again,
stop any earlier service on port 8080 first:

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native
```

Check readiness at `http://127.0.0.1:8080/readyz`. The guide shows a complete
create-and-read workflow. Keep `.local-token` private and use a separate secret
for deployment.

### Use Shanhai in an existing project

Install the published module from mooncakes.io:

```sh
moon add lztxwd6666/shanhai-web
```

Or add the same dependency directly to `moon.mod`:

```text
import {
  "lztxwd6666/shanhai-web@0.4.0",
}
```

Packages are imported under `lztxwd6666/shanhai-web/...`, for example
`lztxwd6666/shanhai-web/web`. The `moon add` command selects the current
release from the registry; the explicit version above matches this checkout.

For local development against a source checkout, list both your app and the
Shanhai checkout in `moon.work`. Keep the `moon.mod` dependency shown above:
workspace membership selects the local source but does not declare a dependency
for your app. For sibling directories, the minimal starter writes:

```text
members = [".", "../shanhai-web"]
```

Relative members are resolved from the workspace file. Move sibling directories
together, or update the checkout member if it moves. The generator uses Moon's
absolute member for non-sibling layouts and checkout names that need escaping.
See the [hello package manifest](examples/hello/moon.pkg) for the imports and
native executable declaration.

Verify this local recipe offline from a Git checkout with
`python3 -B scripts/check_local_consumer.py`.

## Build a service

The [hello example](examples/hello/main.mbt) registers a text route and a JSON
route on the same app. Here is the full entry point:

```moonbit
async fn main {
  let app = @web.App::new()
    .try_get("/", _ => @web.Response::text("hello, 山海"))
    .try_get("/users/{id}", req => {
      @web.Response::json({
        "id": req.param("id").unwrap_or(""),
        "greeting": "welcome",
      })
    })
  try {
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config~)
  } catch {
    err => {
      eprintln("server error: " + err.to_string())
      @env.exit(1)
    }
  }
}
```

Route registration and middleware wrapping return an app. Chain the calls or
keep the returned value. A handler receives a request and may raise an error.
Extractors read path, query, or body data. If a handler raises an `HttpError`,
`Service::call_or_error` converts it to an HTTP response.

Middleware is a list of layers; the first `wrap` is outermost:

```moonbit
app
.wrap(@mw.security_headers())
.wrap(@mw.logger())
.wrap(@mw.cors(config=@mw.CorsConfig::permissive()))
.wrap(@mw.compress())
.wrap(@observe.metrics(registry))
```

Here `@mw` is `lztxwd6666/shanhai-web/middleware` and `registry` is an
`@observe.Registry`. The middleware list, extractors, and error mapping are
described in [web/README.mbt.md](web/README.mbt.md),
[docs/EXTRACTORS.md](docs/EXTRACTORS.md), and
[docs/PROTOCOL.md](docs/PROTOCOL.md).

![Request flow: protocol driver, route matching, middleware and handler, response](docs/assets/readme-request-flow.svg)

Protocol handling lives in the [server](server/README.mbt.md); application
dispatch lives in [`web`](web/README.mbt.md). The
[architecture guide](docs/ARCHITECTURE.md) describes the layer boundaries and
request lifecycle.

## Capabilities

| Area | What ships | Start here |
|---|---|---|
| Routing | Static, `{param}`, `{path:*}`, and closed `{id:\d+}` / `{name:\w+}` segments; static-first precedence; 405 with `Allow`; automatic OPTIONS; named routes and reverse URLs; opt-in trailing-slash redirects; exact-host virtual hosts | [Router](router/README.mbt.md) · [Web API](web/README.mbt.md) · [Canonical paths](docs/ROUTING-CANONICALIZATION.md) |
| Requests and validation | Handler `async (Request) -> Response` (may raise); typed path/query/form/multipart/JSON extractors; shared JSON and URL-encoded form validation contracts (including closed objects and root rules) with a versioned 422 envelope; explicit OpenAPI 3.0.3 named-route metadata with schema components, media, response headers, response links and a route-coverage audit | [Extractors](docs/EXTRACTORS.md) · [Validation](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| Middleware | Security headers, access logs (text/JSON/OTLP), CORS, gzip, signed and server-side sessions, CSRF, Bearer and HS256 JWT auth, policy composition, token-bucket and Redis fixed-window rate limits, i18n, request IDs, metrics, tracing, ETag revalidation | [Middleware](middleware/README.mbt.md) · [Authentication](docs/AUTHENTICATION.md) |
| Files, templates, i18n | Static files with ETag, conditional and range requests, streaming above 1 MiB, traversal guard; compiled resource packs; escape-safe programmatic templates; BCP 47 negotiation | [Files](files/README.mbt.md) · [Resources](resource/README.mbt.md) · [Templates](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| Data and storage | SQLite, PostgreSQL, MySQL/MariaDB with typed tables, shared filters, conditional aggregates, filtered aliased joins, `UNION ALL` composition, composite-key SQLite models, read-only view decoders, savepoint decisions, transactions, schema codegen and migration tools (SQLite and PostgreSQL runners; read-only preview on all three); Redis RESP; LRU/Redis cache; local and S3-compatible storage | [Database guide](docs/DATABASE.md) · [Storage](storage/README.mbt.md) |
| Observability | Prometheus text exposition, latency histograms, structured logs, W3C traceparent spans, OTLP/HTTP metrics, traces and bounded access logs | [Observability](observe/README.mbt.md) · [Performance](docs/PERFORMANCE.md) |
| Client | Pooled HTTP/1.1; multiplexed verified HTTPS/2; bounded conditional, range, POST/PUT/PATCH/DELETE requests; streaming upload; Basic proxy auth; one-response and finite-batch SSE; WebSocket primitives and experimental owned sessions | [HTTP client](client/README.mbt.md) · [Client boundaries](docs/COMPATIBILITY.md#client-transport-boundaries) |
| Operations | Timeouts, per-route body caps, header and message limits, graceful shutdown, `SO_REUSEPORT` workers, environment configuration, TLS live reload | [Server](server/README.mbt.md) · [Production checklist](docs/PRODUCTION-READINESS.md) |

## Testing

Routes, middleware and responses can be tested in-process with
[TestKit](docs/TESTING.md):

```moonbit
async test "a new widget returns JSON" {
  let app = @web.App::new().post("/widgets", req => {
    let count : Int32 = req.json()
    @web.Response::json(count + 1).status(201)
  })
  let response = @testkit.TestRequest::new(@http.Post, "/widgets")
    .with_json(@json.parse("4"))
    .send(app)
  assert_eq(response.status(), 201)
  assert_eq(response.header("content-type"), Some("application/json"))
  assert_eq(response.json(), @json.parse("5"))
}
```

Create a test package as shown in [docs/TESTING.md](docs/TESTING.md), then run
`moon test widget_tests --target native --deny-warn`. For the wire layer,
`server.ScriptedTransport` drives a real connection loop from scripted bytes,
while protocol and provider checks run against real peers.

The repository gates:

```sh
moon fmt --check
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test --target native
moon test --target native --release
moon test --target wasm
python3 scripts/load/tasks_smoke.py
```

Beyond unit tests, CI runs independent-client interop (curl, hyper-h2, Python
`websockets`, aioquic, Node HTTP/2 and proxy fixtures), byte-level codec and
truncation tests, deterministic parser fuzz tests and the DoS smoke test. It
checks [absolute coverage floors](scripts/ci/coverage-absolute.txt) and
[per-package regression baselines](scripts/ci/coverage-baseline.txt), along
with performance ratios, release dry-runs and documented contracts.

### Test results by commit

Use `git rev-parse --short HEAD` to identify your checkout and open its
[CI run](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml).
In `check (ubuntu-latest)`, the `Tests (debug)` and `Tests (wasm)` logs report
native and Wasm totals separately. For live database results, check
`database drivers (live)` in the same run. A skipped or cancelled job is not a pass.

## Examples

| Example | What it shows |
|---|---|
| [Hello](examples/hello) | Text, JSON, and a path parameter |
| [Tasks](examples/tasks/README.md) | Generated JSON CRUD backend with SQLite and health probes |
| [Demo notes](examples/demo-notes/README.md) | Session login, HTML list, JSON detail, and a route group |
| [Catalog view](examples/catalog_view) | Server-rendered catalog search, comparison form, trailing-slash redirects, and conditional HTML/plain previews |
| [Middleware](examples/middleware) | Logging, CORS, compression, sessions, metrics, and ETag revalidation |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | Echo server with `permessage-deflate`; owned client helpers and `ClientSession` over WS/WSS, subprotocols and compression |
| [SSE client](examples/sse_client) | One-response SSE over plain HTTP and verified HTTPS, plus caller-confirmed finite batches |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | TLS with PEM files; per-host certificates and route groups |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | Cleartext HTTP/2, HTTP/3 over QUIC, and HTTPS GET/POST with the default client |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | Typed CRUD, binary column decoding and request transactions against MySQL/MariaDB |
| [SQLite reports](examples/sqlite_job_counts) | Conditional counts, filtered aliased `LEFT JOIN`, `UNION ALL` reports and transactional inventory writes |
| [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | Migration preview/reversal and generated typed models |
| [Storage](examples/storage) | Object storage behind the `Storage` trait, including bounded multipart previews |
| [Resource demo](examples/resource_demo) | Assets embedded in the binary |
| [OTLP access logs](examples/otlp_access_logs) | Bounded access-log batch exported with its matching server span |
| [OpenAPI fixture](examples/openapi_fixture) | Named-route OpenAPI document, live validation, multipart uploads and collection workflows |

## Run and deploy

The server runs on the **native** target. Selected libraries, including
`http`, `router`, `web`, and `testkit`, also support **Wasm**; that does not
include the socket server. Check the [compatibility matrix](docs/COMPATIBILITY.md)
before choosing a platform.

| Transport | Where to learn more |
|---|---|
| HTTP/1.x | [Server and configuration](server/README.mbt.md) |
| HTTP/2 over TLS or cleartext (h2c) | [HTTP/2](http2/README.mbt.md) · [TLS](server/tls/README.mbt.md) |
| HTTP/3 over QUIC | [QUIC](quic/README.mbt.md), which requires `libquiche` |
| WebSocket and SSE | [WebSocket](ws/README.mbt.md) · [SSE](sse/README.mbt.md) |

From the generated app, build with `moon build . --target native --release`.
The native release for the minimal `my/service` starter is
`./_build/native/release/build/my/service/service.exe`; the path depends on the
project's module name and build directory. Set the bind host and port for your
environment. For example, to run this starter on loopback:

```sh
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  ./_build/native/release/build/my/service/service.exe
```

Native libraries for TLS, SQLite, MariaDB, QUIC and zlib are loaded at runtime
with `dlopen` rather than linked at build time. Linux OpenSSL 3.x is the
supported TLS provider, verified on Ubuntu 22.04 and 24.04.

Before deploying, review [timeouts and graceful shutdown](server/README.mbt.md),
[wire behavior and limits](docs/PROTOCOL.md), and the
[production readiness checklist](docs/PRODUCTION-READINESS.md). The default
HTTP/1.x request body cap is 2 MiB and can be overridden per route. Security
headers are not installed automatically; wrap `security_headers()` or write
your own policy. [Performance measurements](docs/PERFORMANCE.md) describe
their workload and environment, not a deployment capacity guarantee.

## 1.x scope

The boundaries are deliberate and documented in
[COMPATIBILITY.md](docs/COMPATIBILITY.md):

- Distribution is available from mooncakes.io as `lztxwd6666/shanhai-web` and from source tags or checkouts.
- Linux is the only supported native OS. Selected Wasm library packages compile and run under Wasm; the socket server does not.
- Routes are registered explicitly. MoonBit has no user-defined attribute macros, and OpenAPI documents come from explicit named-route metadata rather than handler reflection.
- Built-in auth stops at Basic, Bearer and HS256 `jwt_hs256`. JWKS/RS256, OIDC discovery and OAuth2 flows belong to an application verifier or an external gateway.
- MySQL `update_get`, `delete_get`, `insert_get_atomic` and the migration execution runner are unsupported in 1.x. In-place CLI migration apply, general down migrations and a zero-downtime dev runner are 1.x non-goals; SQLite supports preview, freshness checks and reviewed new-copy rehearsal, including one structured reverse rename or reverse index.
- The frozen WebSocket client helpers remain caller-owned primitives; the experimental `ws.ClientSession` adds owned plaintext/WSS sessions, bounded fragmentation, Ping/Pong, subprotocol offers and stateless permessage-deflate without a 1.x stability promise. `consume_sse` adds verified HTTPS to the frozen plain HTTP/1.1 `consume_sse_once` boundary, and `consume_sse_batches` coordinates caller-confirmed finite batches without automatic reconnection or proxies. There is no actor system, background job queue, gRPC/WebTransport, HTTP/3 client, or SQL Server/Oracle driver.

## Documentation and contributing

Start with the [documentation index](docs/README.md), then follow the guide for your task:

- Build and test: [Testing](docs/TESTING.md) · [Extractors](docs/EXTRACTORS.md) · [Database](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [Authentication](docs/AUTHENTICATION.md) · [Security matrix](docs/SECURITY-MATRIX.md)
- Develop and deploy: [Development loop](docs/DEVELOPMENT-LOOP.md) · [Production readiness](docs/PRODUCTION-READINESS.md) · [Linux service](docs/DEPLOY-LINUX.md) · [Container](docs/DEPLOY-CONTAINER.md) · [Releasing](docs/RELEASING.md)
- Reference: [Architecture](docs/ARCHITECTURE.md) · [Protocol details](docs/PROTOCOL.md) · [Compatibility](docs/COMPATIBILITY.md) · [Performance](docs/PERFORMANCE.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md) · [Security policy](SECURITY.md) · [Editor and agent skills](skills)

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [CONVENTIONS.md](CONVENTIONS.md) before
sending a change. The MoonBit dependency surface stays at the standard library.
Use [TestKit](docs/TESTING.md) for application tests and separate integration
tests for wire protocols or backing services.

```sh
moon fmt --check
moon check --target native --deny-warn
moon test --target native
```

## License

[Apache-2.0](LICENSE).
