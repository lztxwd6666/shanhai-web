# 山海 Shanhai

**A batteries-included web framework for [MoonBit](https://www.moonbitlang.com/), modeled on [actix-web](https://actix.rs/).**

Shanhai is a from-scratch HTTP stack: wire codecs, a router, a middleware
pipeline, static files, WebSockets, Server-Sent Events, sessions, CORS, and
observability — all implemented in this repository on top of the MoonBit
standard library and its async runtime. It depends on **no third-party MoonBit
packages**.

```moonbit
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello, 山海")) catch {
    _ => return
  }
  let app = app.get("/users/{id}", req => {
    @web.Response::json({ "id": req.param("id").unwrap_or("") })
  }) catch {
    _ => return
  }
  @server.run(app, config=@server.Config::new(port=8080)) catch {
    err => eprintln("server error: \{err}")
  }
}
```

```console
$ curl localhost:8080/users/42
{"id":"42"}
```

---

## Table of contents

1. [Design](#design)
2. [Packages](#packages)
3. [Quick start](#quick-start)
4. [Routing](#routing)
5. [Handlers and extractors](#handlers-and-extractors)
6. [Middleware](#middleware)
7. [Errors](#errors)
8. [Static files](#static-files)
9. [WebSockets](#websockets)
10. [Server-Sent Events](#server-sent-events)
11. [Sessions and cookies](#sessions-and-cookies)
12. [TLS / HTTPS](#tls--https)
13. [Observability](#observability)
14. [Limits and defaults](#limits-and-defaults)
15. [Testing](#testing)
16. [Examples](#examples)
17. [Project conventions](#project-conventions)
18. [Roadmap](#roadmap)
19. [License](#license)

---

## Design

Shanhai follows three rules.

**Pure codecs, separate from IO.** Everything that reads or writes HTTP lives
in `http/`, `router/`, `files/`, `ws/`, and `sse/`. None of them open a socket.
The same parser that serves TCP serves TLS, tests, and a `wasm-gc` client, and
every parser can be tested against a byte array.

**One handler shape.** actix-web dispatches a `Handler<Args>` over generic
extractor tuples. MoonBit has no generic trait parameters, no associated types,
and no trait impls for function types, so that model does not port. Shanhai uses
a single shape — `async (Request) -> Response raise` — and does extraction
through methods on `Request` (`req.json()`, `req.query()`, `req.param()`). The
result is simpler to read and identical in capability for everything except
compile-time arity checking.

**Own the stack.** Third-party MoonBit web packages exist, but a framework's
core value is its protocol behavior. Shanhai implements its own HTTP/1.1 codec,
router, WebSocket framing, TLS binding, and compression negotiation. The only
dependencies are `moonbitlang/core` and, for TLS, the OpenSSL shim in the
toolchain runtime.

### Architecture

```
             ┌──────────────────────────────────────────────┐
             │                  server/                     │
             │  TCP/TLS accept loop · HTTP driver · limits  │
             └───────────────┬──────────────────────────────┘
                             │  Connection (byte buffer)
             ┌───────────────▼──────────────────────────────┐
             │                   http/                      │
             │  method · status · headers · parse · body ·  │
             │  date · encode · URI                         │
             └───────────────┬──────────────────────────────┘
                             │  Request / Response
             ┌───────────────▼──────────────────────────────┐
             │                    web/                      │
             │  App · Route · Service · Layer · Extract ·   │
             │  Guard · HttpError · Response                │
             └───────┬──────────────────────────────┬───────┘
                     │                              │
        ┌────────────▼───────────┐      ┌───────────▼───────────┐
        │  router/   files/      │      │  middleware/  observe/ │
        │  ws/       sse/        │      │  util/                 │
        └────────────────────────┘      └───────────────────────┘
```

Layering is one-directional: `http` knows nothing of `web`; `web` knows nothing
of `server`; only `server` opens sockets. An import that points up the ladder is
a review blocker.

---

## Packages

| Package | What it is | Depends on |
|---|---|---|
| `http/` | HTTP/1.x wire types and pure codecs: methods, statuses, headers, request-head parsing, body framing, chunked coding, HTTP-date, percent coding, query strings | stdlib only |
| `router/` | Pattern compilation (`/users/{id}`, `/files/{path:*}`) and a precedence-aware route table | stdlib only |
| `util/` | clock, crypto-strength random tokens, ASCII case folding, SHA-1, HMAC-SHA1, request-scoped extensions | stdlib only |
| `web/` | the framework layer: `App`, `Route`, `Service`, middleware `Layer`s, extractors, guards, `HttpError`, `Response` | http, router, util |
| `server/` | the async TCP/TLS accept loop and HTTP/1.x driver, with keep-alive, pipelining, and configured limits; also dispatches HTTP/2 when a connection is h2 | http, http2, web, server/tls |
| `server/tls` | server-side TLS: a self-contained OpenSSL binding driven through memory BIOs | stdlib only + C stub |
| `files/` | static file serving: ranges, ETags, `Last-Modified`, conditional requests, directory listings, traversal protection | http, web, util |
| `ws/` | WebSocket: frame codec, handshake validation, message assembly, ping/pong, close, `permessage-deflate`, and `accept` to serve a connection | http, web, util, util/deflate |
| `sse/` | Server-Sent Events framing and a streaming writer | http, web |
| `middleware/` | access logging, CORS, gzip compression negotiation, signed-cookie sessions | http, web, util |
| `observe/` | a metrics registry with Prometheus text rendering and a metrics middleware | web |
| `db/` | SQL access: a `dlopen`-based SQLite driver with prepared statements, a portable `Value` model, and transactions. PostgreSQL, MySQL, and Redis are planned — see [docs/DATABASE.md](docs/DATABASE.md) | stdlib only + C stub |
| `db/mysql/` | a MySQL/MariaDB client over `dlopen`'d `libmariadb`; text protocol, values always escaped | stdlib only + C stub |
| `db/postgres/` | a PostgreSQL client speaking the wire protocol: MD5 and SCRAM-SHA-256 auth, simple query, SQLSTATE errors | stdlib only |
| `http2/` | HTTP/2 over TLS and h2c: HPACK, framing, flow control | stdlib only |
| `quic/` | HTTP/3 over QUIC: a libquiche binding plus a self-contained UDP socket | libquiche at run time |
| `redis/` | a Redis client in pure MoonBit: RESP codec and typed commands over the async socket | stdlib only |
| `storage/` | object storage: a local backend and an S3-compatible client (put/get/delete/list, multipart upload, presigned URLs) with its own SigV4 | util |
| `template/` | HTML rendering that escapes by default | stdlib only |
| `client/` | an HTTP client: URL parsing, connection pooling, redirects, cookies | stdlib only |
| `cache/` | a cache trait with a bounded LRU and a Redis backend | redis |
| `integrations/` | the seam between layers that must not import each other (currently `DbError` → `HttpError`) | db, web |

Test-only support packages: `server/tls_tests`.

---

## Quick start

```bash
# from the repository root
moon check --target native
moon test  --target native
moon run   examples/hello --target native
```

```console
$ curl localhost:8080/
hello, 山海
$ curl localhost:8080/users/7
{"id":"7","greeting":"welcome"}
```

For HTTPS:

```bash
moon run examples/https --target native
curl -k https://127.0.0.1:8443/health
```

---

## Routing

| pattern | matches | captures |
|---|---|---|
| `/` | only `/` | — |
| `/users` | only `/users` | — |
| `/users/` | only `/users/` (a trailing slash is significant) | — |
| `/users/{id}` | one non-empty segment | `id` |
| `/files/{path:*}` | everything after `/files/` | `path` |

Precedence is actix-web's: **static patterns first**, then dynamic ones ordered
by the length of their leading static prefix, then registration order. A
catch-all therefore loses to everything else, and a static route is never
shadowed by a wildcard registered earlier.

```moonbit
let app = @web.App::new()
let app = app.get("/users/me", _ => @web.Response::text("me")) catch { _ => return }
let app = app.get("/users/{id}", req => @web.Response::text(req.param("id").unwrap_or(""))) catch { _ => return }
// GET /users/me -> "me" (static wins even though the dynamic route was registered later)
```

A path that matches some route but not the request's method yields `405` with an
`Allow` header listing the verbs that do match.

Registration returns a new `App` (immuability by default); the examples use
`let app = app.get(...)` chains.

---

## Handlers and extractors

A handler is `async (Request) -> Response raise`. The `raise` is part of the
type, so the raising extractors below may be called directly: an error becomes
the matching status through `Service::call_or_error`, which is the framework's
single conversion point. Extraction is explicit:

```moonbit
// Path parameter
let id = req.param("id")                       // String?

// Query string (percent-decoded, repeated keys preserved)
let q = req.query()                            // @http.Query
let page = q.get("page")                       // String?

// JSON body, typed
let payload : Map[String, @json.Json] = req.json()

// Raw body
let bytes = req.body()                         // Bytes

// Header
let auth = req.require_header("Authorization") // raises 400 if absent
```

The `Extractor` trait covers the generic cases:

```moonbit
let body : String = @web.extract(req)          // UTF-8 body
let typed : @web.Json[MyType] = @web.extract(req)
```

Body decoders check the content type instead of assuming it:

```moonbit
let form = req.form()             // application/x-www-form-urlencoded
let parts = req.multipart()       // multipart/form-data
for part in parts {
  // part.name, part.filename, part.content_type, part.data
  ignore(part)
}
// opt into a bigger upload budget
let big = req.multipart(limits=@http.MultipartLimits::new(
  parts=20, part_bytes=8 * 1024 * 1024, total_bytes=40L * 1024L * 1024L,
))
ignore(big)
```

Extraction failures are `HttpError`s, so a handler that raises one is answered
with the right status automatically: invalid JSON or a malformed escape is
`400`, a body over the limit is `413`, and a body whose content type does not
match the decoder is `415`.

### Responses

```moonbit
@web.Response::text("hi")
@web.Response::html("<h1>hi</h1>")
@web.Response::json({"ok": true})
@web.Response::bytes(png)
@web.Response::text("no").status(404).header("X-Reason", "missing")

// common non-200 answers
@web.Response::created("/users/7")       // 201 + Location
@web.Response::no_content()              // 204
@web.Response::redirect("/login")        // 302 + Location
@web.Response::permanent_redirect("/x")  // 301 + Location
```

Raising an error from a handler is usually shorter than building a response:

```moonbit
let app = app.get("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => raise @web.HttpError::BadRequest("missing id")
  }
  @web.Response::json({"id": id})
}) catch { _ => return }
```

`HttpError` variants map to 400/401/403/404/405/413/500, and the 500 detail is
dropped before it reaches the client.

---

### Streaming bodies

A route that must not buffer (an upload, a proxy) declares it at registration:

```moonbit
let app = app.route(@http.Method::Post, "/upload", req => {
  let payload = match req.body_stream() {
    Some(p) => p
    None => raise @web.HttpError::Internal("route is not streaming")
  }
  let body = payload.read_all(limit=8L * 1024L * 1024L)
  @web.Response::text("got " + body.length().to_string() + " bytes")
}, streaming=true) catch { _ => return }
```

The driver decides before reading the body, so a streaming route never pays for
a buffered copy. The cap belongs to the handler (`read_all(limit=...)`), which
is also what lets it stream straight to a file or another socket.

Streaming a *response* is `Response::stream`, which the SSE package builds on.

### Introspection

`App::routes()` returns every registered method, pattern, and guard count — what
a startup log or a generated API document needs:

```moonbit
for route in app.routes() {
  println(route.verb + " " + route.pattern)
}
```

## Shared state

MoonBit has no `Any` and no downcast, so there is no `App::data[T]()` that stores
heterogeneous values. The pattern is **a route factory**: the dependency is a
parameter, the app stays monomorphic, and a test supplies a fake with no
registry.

```moonbit
pub(open) trait Deps {
  fn db(self : Self) -> &@db.Conn
}

fn routes(deps : &Deps) -> @web.App {
  let app = @web.App::new()
  let app = app.get("/users/{id}", req => {
    let id = req.param("id").unwrap_or("")
    @web.Response::json({"id": id})   // use Deps::db(deps) here
  }) catch { _ => return app }
  app
}

async fn main {
  let deps = ProdDeps::new()            // or FakeDeps in a test
  @server.run(routes(deps), config=@server.Config::new(port=8080)) catch { _ => () }
}
```

A handler is a closure, so it can also capture the same `&Deps` directly; the
factory form is preferred because the dependency shows up in the function
signature. See `web/deps_pattern_test.mbt` for the tested version.

## Middleware

A middleware is a `Layer`: a name plus `async (Request, Service) -> Response`.
`wrap` order is outermost-first, matching actix-web.

```moonbit
let app = app
  .wrap(@middleware.logger())
  .wrap(@middleware.cors(config=@middleware.CorsConfig::permissive()))
  .wrap(@middleware.compress())
  .wrap(@middleware.session(config=session_config))
  .wrap(@observe.metrics(registry))
```

The chain is evaluated outside-in: with the wraps above, a request passes
logger → CORS → compression → session → metrics → handler, and the response
unwinds in reverse.

Built-in middleware:

| Middleware | Behavior |
|---|---|
| `logger` | one access-log line per request: method, path, status, elapsed ms, size, optional request id |
| `cors` | preflight answering, `Access-Control-Allow-Origin`, credentials and `Vary` handling |
| `compress` | `Accept-Encoding` negotiation (q-values honoured), gzip for bodies over a threshold, skips already-compressed media types |
| `session` | signed session cookie: HMAC-SHA1 over the payload, `HttpOnly`, `SameSite`, `Secure` |
| `metrics` | request counters by method and status class, in-flight gauge |

Write your own by constructing a `Layer`:

```moonbit
let layer = @web.Layer::new("request-id", (req, next) => {
  req.extensions().set("request-id", @util.random_token(16).unwrap_or(""))
  next.call_or_error(req)
})
```

---

## Errors

One framework error type:

```moonbit
pub suberror HttpError {
  Status(code~ : Int32, message~ : String)
  BadRequest(String)         // 400
  Unauthorized(String)       // 401
  Forbidden(String)          // 403
  NotFound(String)           // 404
  MethodNotAllowed(String)   // 405
  PayloadTooLarge(limit~, got~) // 413
  Internal(String)           // 500, detail is logged, never sent
}
```

A handler may `raise` any of these; `Service::call_or_error` turns it into a
response. Non-`HttpError` errors become `500` and their text is dropped — it is
for the log, not the wire.

---

## Static files

```moonbit
let app = app.get("/static/{path:*}", @files.files(
  @files.FilesConfig::new("/srv/www"),
  prefix="/static",
)) catch { _ => return }
```

- Ranges (`Range: bytes=...`, single and multiple), `206 Partial Content`,
  `416 Range Not Satisfiable`.
- `ETag` from mtime+size and `Last-Modified`; `If-None-Match` and
  `If-Modified-Since` yield `304`.
- `If-Match` / `If-Unmodified-Since` semantics live in `files/conditional.mbt`.
- Directory index files, optional listings, and a MIME table.
- Traversal protection rejects `..` segments after percent-decoding, backslashes,
  and NUL bytes.

---

## WebSockets

```moonbit
let app = app.get("/ws", (req) => {
  let key = @ws.validate(req) catch { _ => return @web.Response::text("bad upgrade").status(400) }
  @ws.upgrade_response(req, key)
}) catch { _ => return }
```

The frame codec (`@ws.encode` / `@ws.decode`) is independent of the server so it
can be driven over any byte stream. `@ws.Conn` adds message assembly:
fragmentation, ping→pong, and close semantics.

The handshake is validated against RFC 6455: method, `Upgrade`, `Connection`,
version 13, and a 16-byte key. The accept key is `base64(SHA1(key + GUID))`.

---

## Server-Sent Events

```moonbit
let event = @sse.Event::new(data="{\"tick\":1}", kind="tick", id="1")
event.encode()   // "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"
@sse.Event::ping(comment="keep-alive").encode()   // ": keep-alive\n\n"
```

`sse` owns the framing; sending each event as its own chunk is the server's job,
because a client dispatches an event when it reads the blank line. `Stream`
writes events through a `BodySink`, which the server supplies.

---

## Sessions and cookies

```moonbit
let secret = @util.crypto_random(32).unwrap_or(@utf8.encode("dev-only"))
let config = @middleware.SessionConfig::new(secret=secret)
app.wrap(@middleware.session(config=config))
```

The session cookie is **signed, not encrypted**: the payload is visible to the
client. Store only an identifier or non-sensitive state. The signature is
HMAC-SHA1 and is compared in constant time.

Read in a handler with `req.extensions().get("session")`; write with
`req.extensions().set("session-new", value)` and the middleware re-issues the
cookie.

---

## TLS / HTTPS

`server/tls` is Shanhai's own OpenSSL binding. It uses memory BIOs and explicit
pumping, so TLS never blocks and is driven by the async loop.

```moonbit
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

Design notes:

- **No build-time OpenSSL.** `libssl` is resolved with `dlopen` at first use; no
  OpenSSL headers, no `-lssl` at link time.
- **Memory BIOs.** The record layer reads and writes in-memory buffers. That
  makes the handshake testable against byte arrays and lets the server decide
  when to read and write the socket.
- **One context per server, one connection per client.** The context loads the
  PEM chain and key and checks they match before serving.

Verified end-to-end against `curl`: TLS 1.3 handshake, HTTP/1.1 over TLS,
keep-alive, and JSON endpoints.

---

## Deployment

Configuration comes from the environment, and the defaults are the safe ones:

```bash
SHANHAI_HOST=0.0.0.0 SHANHAI_PORT=8080 \
SHANHAI_MAX_CONNECTIONS=2048 SHANHAI_REUSE_PORT=1 \
  ./my-service
```

| Variable | Meaning |
|---|---|
| `SHANHAI_HOST` / `SHANHAI_PORT` | bind address |
| `SHANHAI_MAX_CONNECTIONS` | connection cap |
| `SHANHAI_HEAD_TIMEOUT_MS` / `SHANHAI_BODY_TIMEOUT_MS` / `SHANHAI_IDLE_TIMEOUT_MS` | the three deadlines |
| `SHANHAI_REUSE_PORT` | `1` to share the port across processes |

**Workers.** MoonBit's async runtime is single-threaded and cooperative, so one
process uses one core. `SHANHAI_REUSE_PORT=1` lets N processes bind the same
port and the kernel distributes connections — no shared state, no lock. Run one
process per core.

## Observability

```moonbit
let registry = @observe.Registry::new()
app.wrap(@observe.metrics(registry))

// expose
app.get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
```

Counters are `UInt64`, gauges are `Int64`, labels are emitted verbatim, and the
renderer produces Prometheus text exposition format 0.0.4.

The access logger emits one line per request:

```
GET /users/42 200 3ms 31B id=6f0a...
```

---

## Limits and defaults

Every parser takes an explicit limit; defaults live in one place per package.

| Area | Default | Source |
|---|---|---|
| Request head | 16 KiB | `http.default_limits.head` |
| Header fields | 100 | `http.default_limits.fields` |
| Header line | 8 KiB | `http.default_limits.line` |
| Buffered body | 2 MiB | `server.default_body_limit` |
| WebSocket payload | 64 KiB | `ws.default_limits.max_payload` |
| WebSocket control frames | 125 bytes | RFC 6455 |
| Max connections | 1024 | `server.Config` |
| Gzip threshold | 512 bytes | `middleware.CompressConfig` |

A body larger than its limit is `413` before it is buffered. The same cap
applies to a chunked body and to a streamed payload, and a route can lower (or
raise) it with `body_limit=` at registration; a declared length over the cap is
refused before `100 Continue`. A head that never completes is `431`. A message
framed with both `Content-Length` and `Transfer-Encoding` is rejected — that
ambiguity is request smuggling.

---

## Testing

```bash
moon test --target native            # 186 tests
moon test --target native --release
moon check --target native --deny-warn
moon check --target wasm-gc --deny-warn
moon fmt --check
```

Testing strategy:

- **Byte-exact codec tests.** Parsers assert on serialized bytes, not just on
  parsed structs, so a change in whitespace or ordering is caught.
- **Truncation and chunking.** Every parser is fed input split at awkward
  boundaries; `Incomplete` must be reported, never a wrong answer.
- **Scripted transports.** `server/driver_test.mbt` drives the real connection
  loop over an in-memory byte queue, covering keep-alive, pipelining, chunked
  bodies, and 400 handling without a socket.
- **Temporary-directory tests.** Static files are exercised against a real
  filesystem: ranges, 304s, traversal rejection, listings.
- **TLS.** `server/tls_tests` loads a real certificate, rejects bad credentials,
  and confirms the handshake waits for client bytes.

---

## Examples

| Example | Shows |
|---|---|
| `examples/hello` | two routes, a path parameter, JSON, plaintext serving |
| `examples/https` | the same service over TLS with a PEM certificate and key |
| `examples/middleware` | logging, CORS, compression, sessions, metrics |

Run one with `moon run examples/<name> --target native`.

---

## Project conventions

Fixed at project start; see [CONVENTIONS.md](CONVENTIONS.md).

- One package = one concern, directory-named, targeting 1,200 implementation
  lines with a 3,000-line cap.
- Layering is one-directional; upward imports are review blockers.
- **Third-party MoonBit packages are forbidden.** Only `moonbitlang/core` and
  the toolchain runtime may be used.
- `moon fmt` before every commit; `moon fmt --check` in CI.
- Doc comments on every `pub` definition.
- No `panic()` on peer input; typed errors only.
- 80% line coverage per package is the target; wire codecs are tested
  byte-exactly.

---

## Roadmap

See [docs/ROADMAP.md](docs/ROADMAP.md) for the phased plan. HTTP/1.0 through
HTTP/3 are implemented: HTTP/1.0/1.1, HTTP/2 over TLS (ALPN) and h2c, and
HTTP/3 over QUIC via libquiche. OpenAPI is not planned as a macro.
Companion documents:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — layer graph, request lifecycle,
  key types, and why each decision was made.
- [docs/PROTOCOL.md](docs/PROTOCOL.md) — the exact HTTP/1.1, WebSocket, and TLS
  behavior Shanhai implements.
- [docs/EXTRACTORS.md](docs/EXTRACTORS.md) — how extraction works without
  actix-web's `Handler<Args>`, and why.
- [docs/DATABASE.md](docs/DATABASE.md) — the data-access design: driver shape,
  PostgreSQL wire protocol, MariaDB binding, Redis RESP, cache, migrations.
- [docs/REVIEW-2026-12.md](docs/REVIEW-2026-12.md) — the external architecture
  review and exactly what was fixed, deferred, or rejected.
- [CONVENTIONS.md](CONVENTIONS.md) — the engineering rules fixed at project
  start.

### Editor and agent support

The repository ships three skills under `skills/` and a Claude Code plugin
manifest (`.claude-plugin/plugin.json`):

| Skill | Use it when |
|---|---|
| `shanhai-web-framework` | building a service: routes, middleware, TLS, static files |
| `shanhai-router` | a route does not match, or precedence questions |
| `shanhai-testing` | writing or fixing tests for Shanhai |

Each package also has a `README.mbt.md`, which `moon doc` renders and which is
the first place to look for that package's public surface.

## Project health

| Concern | Where |
|---|---|
| Engineering rules | [CONVENTIONS.md](CONVENTIONS.md) |
| How to contribute | [CONTRIBUTING.md](CONTRIBUTING.md) |
| Security policy and threat notes | [SECURITY.md](SECURITY.md) |
| Versioning and platform support | [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) |
| Measured throughput, with baselines | [docs/PERFORMANCE.md](docs/PERFORMANCE.md) |
| What is planned, and in what order | [docs/ROADMAP.md](docs/ROADMAP.md) |

Reproduce the benchmark numbers with:

```bash
sh scripts/benchmark.sh
```

## License

Apache-2.0. See [LICENSE](LICENSE).
