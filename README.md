# 山海 Shanhai

![Shanhai Web: a web framework for MoonBit with HTTP/1.0 through HTTP/3, WebSocket, SSE, TLS, SQL, Redis, S3-compatible storage and an HTTP client in one repository](docs/assets/readme-hero.svg)

**A web framework for [MoonBit](https://www.moonbitlang.com/) — HTTP/1.0 through HTTP/3, WebSocket, SSE, TLS, SQL, Redis, S3-compatible storage and an HTTP client in one repository, with `moonbitlang/core` as its only MoonBit dependency.**

[![Module version](https://img.shields.io/badge/version-0.5.0-blue)](CHANGELOG.md)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![Target compatibility](https://img.shields.io/badge/native%20%7C%20selected%20wasm-packages-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

**English** · [简体中文](README.zh.md) · [日本語](README.ja.md)

Shanhai (山海, "mountain and sea") is a native-first web framework written in MoonBit. Routes, middleware, protocol drivers, typed data access, object storage and observability ship in one module, so a service starts from one dependency instead of a stack of third-party packages.

## Quick start

Run the hello service from a checkout on Linux with a MoonBit toolchain and C compiler.

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native --frozen
```

In a second terminal:

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

Those replies come from two routes on one `App`:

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

### Use Shanhai in an existing project

```sh
moon add lztxwd6666/shanhai-web
```

Or add the dependency directly to `moon.mod`:

```text
import {
  "lztxwd6666/shanhai-web@0.5.0",
}
```

Packages are imported under `lztxwd6666/shanhai-web/...`, for example `lztxwd6666/shanhai-web/web`. `moon add` selects the current release; the explicit version above matches this checkout.

For local development against a source checkout, list both your app and the Shanhai checkout in `moon.work`, and keep the `moon.mod` dependency above — workspace membership selects the local source but does not declare a dependency. For sibling directories, the minimal starter writes:

```text
members = [".", "../shanhai-web"]
```

Relative members resolve from the workspace file. Move sibling directories together, or update the checkout member if it moves. The unified Python CLI writes relative workspace members; the legacy shell starter can use Moon's absolute member for non-sibling layouts or names that need escaping. See the [hello package manifest](examples/hello/moon.pkg) for the imports and native executable declaration.

### Start from a generated backend

Run each recipe from the framework checkout. Stop your own earlier service on port 8080, or set `SHANHAI_PORT` to an unused port.

**Minimal service** (Python for generation and development; no SQLite):

```sh
python3 scripts/shanhai.py new --starter minimal ../my-service
cd ../my-service
moon test . --target native --frozen
moon run . --target native --frozen -- --check-config
moon run . --target native --frozen
```

Try `/` and `/users/7` at `http://127.0.0.1:8080`. The config check does not bind a port. For foreground rebuild/restart and the middleware recipe, use the `dev` command printed by `new` and the [development guide](docs/DEVELOPMENT-LOOP.md#minimal-http-starter). Without Python, the legacy `sh scripts/new-project.sh ../my-service my/service` generates a simpler service for direct Moon commands, without the unified CLI's generated TestKit test, config check or foreground runner.

**Tasks API** (SQLite migrations, validation, pagination, JSON logs and health probes):

```sh
python3 scripts/shanhai.py new ../my-api
cd ../my-api
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native --frozen
```

Check readiness at `http://127.0.0.1:8080/readyz`; keep `.local-token` private and use a separate secret for deployment. The [Tasks guide](examples/tasks/README.md) walks through create-and-read flows and production notes.

## How a request moves

![Request path: GET /users/42 enters the server protocol driver, matches /users/{id} in the router, passes optional middleware, runs the handler, and returns 200 OK with JSON](docs/assets/readme-request-flow.svg)

In the diagram, `curl` sends `GET /users/42`; the server parses the head, reads the body and writes the response, while the app routes to `/users/{id}`, runs optional middleware around the handler, and turns errors into responses.

Handlers receive a `Request`, return a `Response` and may raise. When a handler raises `HttpError`, `Service::call_or_error` turns it into the matching HTTP response; typed extractors read path, query, form, multipart and JSON data. Middleware registers in layers around the handler, and the first `wrap` is outermost.

Two ideas run through the code:

- **Wire codecs and route matching are separate from I/O.** The pure parsers handle bytes without opening sockets; drivers (including the experimental owned WebSocket session) use the server transport. Tests feed byte arrays cut at every boundary, where a parser must report "incomplete" instead of a wrong value. `server.ScriptedTransport` drives the real HTTP/1.1 connection loop from an in-memory queue; TestKit exercises an app without binding a port.
- **Protocol behavior is checked against independent peers.** HTTP/2 against curl/nghttp2 and hyper-h2; WebSocket against Python `websockets`; HTTP/3 against `aioquic` with `libquiche`; TLS against curl, Node.js and OpenSSL; the default client against a Node.js HTTP/2 server and proxy fixture. The CI workflow also defines byte-level truncation tests, deterministic parser fuzz tests, a DoS smoke test, and coverage and performance gates.

## What ships

| Area | What you get | Start here |
|---|---|---|
| Protocols | HTTP/1.0, HTTP/1.1, HTTP/2 (ALPN and h2c), HTTP/3 over QUIC (including an opt-in one-port HTTPS/HTTP/3 origin), WebSocket with `permessage-deflate`, and SSE — implemented in this repository. | [Protocol details](docs/PROTOCOL.md) · [Server](server/README.mbt.md) |
| Routing & requests | Static, typed `{param}`, `{path:*}` and constrained segments; static-first precedence; 405 with `Allow`; automatic OPTIONS; named routes and reverse URLs; virtual hosts with one-label wildcards; typed path/query/form/multipart/JSON extractors; bounded streaming form extraction with shared validation; shared JSON and form validation with a versioned 422 envelope; explicit named-route OpenAPI 3.0.3 metadata. | [Router](router/README.mbt.md) · [Extractors](docs/EXTRACTORS.md) · [Validation](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| Middleware & auth | Opt-in security headers, CORS, gzip, signed and server-side sessions, CSRF, Basic, Bearer and HS256 JWT auth, policy composition, token-bucket and Redis fixed-window rate limits, request IDs, metrics, tracing and ETag revalidation. | [Middleware](middleware/README.mbt.md) · [Authentication](docs/AUTHENTICATION.md) |
| Data & storage | SQLite, PostgreSQL and MySQL/MariaDB with typed tables, shared filters, conditional aggregates, filtered aliased joins, `UNION ALL` composition, transactions, schema codegen and migration tools (SQLite/PostgreSQL runners; read-only preview on all three); Redis RESP; LRU/Redis cache; local and S3-compatible object storage with SigV4, paginated listing, multipart uploads and presigned URLs. | [Database guide](docs/DATABASE.md) · [Storage](storage/README.mbt.md) |
| Files, templates & i18n | Static files with ETag, conditional and range requests, streaming above 1 MiB and a traversal guard; compiled resource packs; escape-safe templates with streaming output; BCP 47 language negotiation. | [Files](files/README.mbt.md) · [Resources](resource/README.mbt.md) · [Templates](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| Observability | Prometheus metrics, latency histograms, structured logs, W3C `traceparent` spans and OTLP/HTTP export for metrics, traces and bounded access logs. | [Observability](observe/README.mbt.md) · [Performance](docs/PERFORMANCE.md) |
| HTTP client | Pooled HTTP/1.1; multiplexed verified HTTPS/2 for eligible `Client::send` requests; conditional, range, buffered and streaming requests, and authenticated CONNECT for eligible HTTPS paths; known-length (`send_upload`) and unknown-length (`send_stream`) uploads; opt-in host-only cookie jar; one-response, reconnect, finite-batch and bounded same-URL SSE (`subscribe_sse`); experimental WebSocket `ClientSession`. | [HTTP client](client/README.mbt.md) |
| Operations | Head, body and idle deadlines; per-route body caps; header and message limits; graceful shutdown and drain; `SO_REUSEPORT` workers; environment configuration, explicit listener profiles; live TLS reload; opt-in one-port HTTPS/HTTP/3 with coordinated drain and certificate replacement. | [Server](server/README.mbt.md) · [Production checklist](docs/PRODUCTION-READINESS.md) |

## Platforms and 1.x scope

Linux is the only supported native service platform. Features load their required system libraries at runtime through `dlopen`: OpenSSL 3.x, SQLite, `libmariadb`, `libquiche` and zlib. Selected library packages also compile for Wasm — `cache` (in-process LRU only), `http`, `http2`, `router`, `util`, `db/schema_codegen`, `files`, `sse`, `template`, `validation`, `web`, `testkit`, `i18n`, `resource` and `openapi`; `http`, `http2`, `router` and `validation` run under Wasm-GC. There is no socket server on Wasm. The [host-owned SSE example](scripts/wasm_http_host/sse/README.md) verifies finite HTTP response decoding and cursor handling in a network-disabled linear-Wasm guest. Shanhai is distributed on mooncakes.io as `lztxwd6666/shanhai-web`, from source tags or checkouts, under Apache-2.0.

Boundaries are deliberate and documented in [COMPATIBILITY.md](docs/COMPATIBILITY.md):

- Linux OpenSSL 3.x is supported within the verified Ubuntu 22.04/24.04 scope; HTTP/3 has a hosted libquiche 0.30.1/aioquic 1.9.3 verification. See [native provider requirements](docs/COMPATIBILITY.md#native-tls-and-quic-providers). Verify your deployment image and workload; the Linux service and container Tasks examples are not capacity or provider certification.
- Routes and OpenAPI metadata are explicit because MoonBit has no user-defined attribute macros; documents do not come from handler reflection.
- Built-in auth stops at Basic, Bearer and HS256 `jwt_hs256`. JWKS/RS256, OIDC discovery and OAuth2 flows belong to an application verifier or an external gateway.
- SQLite and MySQL are synchronous and block the calling thread; prefer asynchronous PostgreSQL for concurrent network database I/O. MySQL typed binding and raw-byte decoding still use the text protocol, not server-side prepared statements or the binary result protocol.
- MySQL omits `update_get`, `delete_get`, `insert_get_atomic` and a migration execution runner in 1.x. In-place CLI apply, general down migrations and a zero-downtime dev runner are non-goals; SQLite supports preview, freshness checks and reviewed new-copy rehearsal.
- The frozen WebSocket helpers remain caller-owned primitives; `ws.ClientSession` is experimental without a 1.x stability promise and does not promise automatic reconnect, proxies or concurrent operations. One-response SSE never reconnects automatically; the separate bounded subscription does not extend that one-response stability promise.
- There is no actor system, background job queue, gRPC/WebTransport, HTTP/3 client, or SQL Server/Oracle driver.

## Examples

The [examples](examples) directory contains runnable services and fixtures, each with its own checks. Highlights:

| Example | What it shows |
|---|---|
| [Hello](examples/hello) | The first text and JSON routes, plus a path parameter |
| [Tasks](examples/tasks/README.md) | Generated JSON CRUD backend with SQLite, validation, pagination, JSON logs and health probes |
| [Demo notes](examples/demo-notes/README.md) | Session login, HTML list, JSON detail and a route group |
| [Catalog view](examples/catalog_view) | Server-rendered catalog search, comparison form, trailing-slash redirects and conditional HTML/plain previews |
| [Middleware](examples/middleware) | Logging, CORS, compression, sessions, metrics and ETag revalidation |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | Echo server with `permessage-deflate`; caller-owned client helpers and experimental `ClientSession` over WS/WSS |
| [SSE client](examples/sse_client) | One-response SSE over HTTP and verified HTTPS, plus caller-confirmed finite batches and bounded subscriptions |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | TLS with PEM files; per-host certificates and route groups |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | Cleartext HTTP/2, HTTP/3 over QUIC, and HTTPS GET/POST with the default client |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | Typed CRUD, raw bytes/empty BLOB/NULL on the text protocol, and request transactions against MySQL/MariaDB |
| [SQLite reports](examples/sqlite_job_counts) · [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | Conditional aggregates and joins, `UNION ALL` reports, migration preview/rehearsal and generated models |
| [Storage](examples/storage) · [Resource demo](examples/resource_demo) | Object storage behind the `Storage` trait; assets embedded in the binary |
| [OTLP access logs](examples/otlp_access_logs) · [OpenAPI fixture](examples/openapi_fixture) | Bounded OTLP access-log export with a matching span; named-route OpenAPI, live validation and multipart uploads |

## Documentation and contributing

Start at the [documentation index](docs/README.md).

- Build and test: [Testing](docs/TESTING.md) · [Extractors](docs/EXTRACTORS.md) · [Database](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [Authentication](docs/AUTHENTICATION.md) · [Security matrix](docs/SECURITY-MATRIX.md)
- Develop and deploy: [Development loop](docs/DEVELOPMENT-LOOP.md) · [Production readiness](docs/PRODUCTION-READINESS.md) · [Linux service](docs/DEPLOY-LINUX.md) · [Container](docs/DEPLOY-CONTAINER.md) · [Releasing](docs/RELEASING.md)
- Reference: [Architecture](docs/ARCHITECTURE.md) · [Protocol details](docs/PROTOCOL.md) · [Compatibility](docs/COMPATIBILITY.md) · [Performance](docs/PERFORMANCE.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md) · [Security policy](SECURITY.md) · [Editor and agent skills](skills)

### Test results by commit

The [CI workflow](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml) defines native and Wasm tests, live database tests and independent-client checks for configured branch pushes and pull requests. For a particular commit, open its actual CI run: `Tests (debug)` and `Tests (wasm)` report native and Wasm totals, and `database drivers (live)` reports live-database passes. A job that did not run, was skipped or was cancelled is not a pass.

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [CONVENTIONS.md](CONVENTIONS.md) before sending a change. Use [TestKit](docs/TESTING.md) for application tests and separate integration tests for wire protocols or backing services. The MoonBit dependency surface stays at the standard library.

## License

[Apache-2.0](LICENSE).
