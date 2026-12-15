# 山海 Shanhai

**A batteries-included web framework for [MoonBit](https://www.moonbitlang.com/), modeled on [actix-web](https://actix.rs/).**

[![version](https://img.shields.io/badge/version-1.1.0-blue)](CHANGELOG.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![targets](https://img.shields.io/badge/targets-native%20%7C%20wasm-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

**English** · [简体中文](README.zh.md) · [日本語](README.ja.md)

Shanhai is a complete HTTP stack written from scratch in MoonBit. Wire codecs,
a router, a middleware pipeline, static files, WebSockets, Server-Sent Events,
sessions, TLS, HTTP/2, HTTP/3, SQL drivers, Redis, S3 storage, and metrics all
live in this repository and build only on `moonbitlang/core` — **no third-party
MoonBit packages**.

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

```console
$ curl localhost:8080/users/42
{"id":"42","greeting":"welcome"}
```

---

## Contents

- [Why Shanhai](#why-shanhai)
- [Feature highlights](#feature-highlights)
- [Quick start](#quick-start)
- [A guided tour](#a-guided-tour)
- [Configuration and deployment](#configuration-and-deployment)
- [Limits and defaults](#limits-and-defaults)
- [Protocol support](#protocol-support)
- [Architecture](#architecture)
- [Packages](#packages)
- [Examples](#examples)
- [Testing and quality gates](#testing-and-quality-gates)
- [Coming from actix-web](#coming-from-actix-web)
- [Contributing](#contributing)
- [Roadmap](#roadmap)
- [License](#license)

---

## Why Shanhai

MoonBit has an async runtime and an HTTP client, but no web framework. Shanhai
brings actix-web's structure to MoonBit, and fills the gaps a real service needs
that neither MoonBit nor actix ships in one place: SSE, CORS, signed sessions,
security headers, CSRF, metrics, object storage, and a static-file server.

Four principles shape every design decision:

- **Own the stack.** A framework's core value is its protocol behavior, so
  Shanhai implements its own HTTP/1.1 codec, router, WebSocket framing, HTTP/2
  (HPACK), TLS binding, and compression negotiation. Correctness never depends
  on someone else's churn.
- **Pure codecs, separate from IO.** `http`, `router`, `ws`, `sse`, and `http2`
  never open a socket. The same parser serves TCP, TLS, and tests, and every
  parser can be checked against a byte array.
- **Safe by default.** Every request has a deadline, every body has a size cap,
  every header has a count cap, and security headers are one
  `wrap(@middleware.security_headers())` away (they are not installed
  automatically).
- **One honest surface.** A documented feature is a real, tested feature. CI
  compiles every README snippet, so the docs cannot drift from the API.

---

## Feature highlights

| Area | What you get |
|---|---|
| **Routing** | Static, `{param}`, and `{path:*}` patterns with actix-web precedence; automatic `405` + `Allow`, `404`, and `OPTIONS` |
| **Handlers** | One shape, `async (Request) -> Response`; extractors as methods (`param`, `param_typed`, `query`, `json`, `form`, `multipart`); a raised `HttpError` maps to the right status |
| **Responses** | `text`, `html`, `json`, `bytes`, `stream`, redirects, `204`, cookies; one `HttpError` type maps to the right status |
| **Middleware** | Access logging (text or JSON), CORS, gzip, signed and server-side sessions, security headers, CSRF, bearer auth, metrics |
| **Protocols** | HTTP/1.0, HTTP/1.1, HTTP/2 (ALPN + h2c), HTTP/3 over QUIC, WebSocket (with `permessage-deflate`), SSE |
| **Static files** | Ranges, ETags, conditional requests, directory listings, MIME table, traversal protection |
| **TLS** | Self-contained OpenSSL binding via memory BIOs, resolved with `dlopen` — no build-time dependency |
| **Data** | SQLite, PostgreSQL (SCRAM-SHA-256), MySQL/MariaDB; Redis; a cache trait (LRU + Redis); SQL migrations; typed rows |
| **Storage** | `Storage` trait with a local backend and an S3-compatible client (SigV4, multipart, presigned URLs) |
| **Observability** | Prometheus metrics and OTLP/HTTP export; latency histograms; W3C traceparent propagation and OTLP/HTTP traces |
| **Security** | CSP/HSTS defaults, CSRF double-submit tokens, bearer auth, scrypt password hashing, constant-time compares |
| **Client** | An HTTP client with pooling, redirects, and a cookie jar |
| **Ops** | Graceful shutdown, per-route body limits, timeouts, `SO_REUSEPORT` workers, configuration from the environment |

---

## Quick start

### Prerequisites

- The MoonBit toolchain (stable). Check with `moon version`.
- For the native target: a C toolchain, because the TLS, SQLite, MySQL, and QUIC
  bindings compile small C stubs.

### Run the examples from source

```bash
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
moon run examples/hello --target native
```

```console
$ curl localhost:8080/
hello, 山海
$ curl localhost:8080/users/7
{"id":"7","greeting":"welcome"}
```

### Start your own backend

From the checkout, stop `hello` first or set a different `SHANHAI_PORT`.
With Python 3 and the system SQLite library installed:

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native
```

In a second terminal in the new project:

```sh
curl -i http://127.0.0.1:8080/readyz
curl -i -H "Authorization: Bearer $(cat .local-token)" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":false}' http://127.0.0.1:8080/api/tasks
```

The [Tasks API](examples/tasks/README.md) includes authenticated CRUD,
typed input, validation, pagination, SQLite migrations, JSON logs and health
probes. `.local-token` is private and ignored by Git. Use a separate secret
and terminate TLS before deployment. The generator refuses existing paths.

For a minimal service without Python, authentication or SQLite, run
`sh scripts/new-project.sh ../my-service my/service` in the checkout, then
`cd ../my-service` and `moon run . --target native`.

### Use it as a dependency

The generated `moon.work` lists your module and this checkout as members.
The minimal scaffold registers the checkout by its absolute path, so moving
both directories together still requires updating that entry.

To make a pair of sibling directories portable, use a relative checkout path.
For `my-service/` beside `shanhai-web/`, the two-member
`my-service/moon.work` is:

```text
members = [".", "../shanhai-web"]
```

Relative paths start from the directory containing `moon.work`. If you have
other workspace members, keep them and change only the checkout entry.
After moving the pair, check it from the app directory:

```sh
moon check . --target native --frozen
```

For an existing project, use the same [local workspace layout](https://docs.moonbitlang.com/en/stable/toolchain/moon/module.html)
and copy the `shanhai/shanhai` import from the generated `moon.mod`.
The opening example uses this `moon.pkg`:

```text
supported_targets = "-all+native"

import {
  "moonbitlang/core/env",
  "shanhai/shanhai/server",
  "shanhai/shanhai/web",
}

pkgtype(kind: "executable")
```

---

## A guided tour

### Routing

| Pattern | Matches | Captures |
|---|---|---|
| `/` | only `/` | — |
| `/users` | only `/users` | — |
| `/users/` | only `/users/` (a trailing slash is significant) | — |
| `/users/{id}` | one non-empty segment | `id` |
| `/files/{path:*}` | everything after `/files/` | `path` |

Precedence is actix-web's: **static patterns first**, then dynamic patterns by
the number of their leading static segments; among dynamic patterns with the
same leading static prefix, registration order decides. An unguarded catch-all
registered before a same-prefix dynamic route makes that route unreachable
(`App::check` rejects the registration at startup); registered after one, it
serves only the paths the earlier route does not match. A guarded route may
reject a request, so it never provably shadows a later one and `App::check`
accepts it. A static route is never shadowed by a wildcard, whichever of the two
was registered first.

```moonbit
let app = @web.App::new()
let app = app.get("/users/me", _ => @web.Response::text("me")) catch { _ => return }
let app = app.get("/users/{id}", req => @web.Response::text(req.param("id").unwrap_or(""))) catch { _ => return }
// GET /users/me -> "me": the static route wins even though the dynamic one was registered later.
```

A path that matches a route but not the method yields `405` with an `Allow`
header. Registration returns a new `App` (immutable by default), so the examples
use `let app = app.get(...)` chains.

### Handlers and extractors

A handler is `async (Request) -> Response`, and it **may raise**: the framework
converts a raised `HttpError` to the matching response through its single
conversion point, `Service::call_or_error`. Extractors that can fail are called
inside a `catch` or with `try`.

> The `raise` is not spelled in the `Handler` alias itself: `moon fmt` normalizes
> the declaration and drops it, and MoonBit infers the effect anyway. The
> contract is unchanged — a handler that raises still compiles, and its error
> still becomes a response.

```moonbit
let id = req.param("id")                        // String?
let id : Int64 = req.param_typed("id")          // parsed; a bad value is a 400
let page = req.query_int("page")                // Int64?
let q = req.query()                             // @http.Query, percent-decoded
let payload : Map[String, @json.Json] = req.json()
let bytes = req.body()                          // Bytes
let auth = req.require_header("Authorization")  // raises 400 if absent
```

Body decoders check the content type instead of assuming it:

```moonbit
let form = req.form()        // application/x-www-form-urlencoded
let parts = req.multipart()  // multipart/form-data; 413 over the limit, 415 on the wrong type
```

### Responses and errors

```moonbit
@web.Response::text("hi")
@web.Response::html("<h1>hi</h1>")
@web.Response::json({"ok": true})
@web.Response::bytes(png)
@web.Response::text("no").status(404).header("X-Reason", "missing")

@web.Response::created("/users/7")       // 201 + Location
@web.Response::no_content()              // 204
@web.Response::redirect("/login")        // 302 + Location
```

Raising an error is often shorter than building a response:

```moonbit
let app = app.get("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => raise @web.HttpError::BadRequest("missing id")
  }
  @web.Response::json({"id": id})
}) catch { _ => return }
```

`HttpError` maps to 400/401/403/404/405/413/500 for its fixed variants;
`HttpError::Status(code, message)` carries any status (for example 415 or 422),
so the fixed list is not the whole set. `Internal` sends only "internal server
error". The access logger omits the internal detail by default; opt in only if
your errors are safe to record. The `Status` message is sent to the client as
given, so do not put internals in a 5xx `Status`.

### Streaming

Count upload bytes as they arrive on HTTP/1.x or HTTP/2. The HTTP/3 driver
returns `501` for routes with `streaming=true`.

```moonbit
let app = app.try_post(
  "/upload",
  req => {
    guard req.body_stream() is Some(payload) else {
      raise @web.HttpError::Internal("missing upload stream")
    }
    let mut count = 0L
    while payload.read() is Some(chunk) {
      count = count + chunk.length().to_int64()
    }
    @web.Response::text("got " + count.to_string() + " bytes")
  },
  streaming=true,
  body_limit=8L * 1024L * 1024L,
)
```

Set `body_limit` on the route to raise the default 2 MiB cap to 8 MiB.
`read_all(limit=…)` buffers the entire body and cannot raise the route cap.
Let read errors propagate. On HTTP/1.1, a body that ends before its declared
length gets `400`; a body over the cap gets `413`.

`Response::stream(producer, length=…)` streams a response body;
the optional `length` frames it with `Content-Length` instead of chunked (read
back with `Response::stream_length`), and the SSE package is built on the sink
the producer receives.

### Middleware

A middleware is a `Layer`: a name plus `async (Request, Service) -> Response`.
**The first `wrap` is the outermost layer**, so the stack reads in registration
order.

> This is the opposite of actix-web, where the last `wrap` is outermost. A stack
> copied from actix runs in reverse; reorder it.

```moonbit
let app = app
  .wrap(@middleware.security_headers())
  .wrap(@middleware.logger())
  .wrap(@middleware.cors(config=@middleware.CorsConfig::permissive()))
  .wrap(@middleware.compress())
  .wrap(@observe.metrics(registry))
```

With these wraps a request passes security → logger → CORS → compression →
metrics → handler; the response unwinds in reverse.

| Middleware | Behavior |
|---|---|
| `security_headers` | CSP, HSTS, `nosniff`, `X-Frame-Options`, referrer and permissions policy; `plaintext()` drops HSTS |
| `logger` | one access-log line per completed dispatch; JSON via `LoggerConfig::json()` |
| `request_id` | generate a request id for logs and one response `X-Request-Id` field |
| `cors` | preflight answering, origin policy, credentials, `Vary` |
| `compress` | `Accept-Encoding` negotiation (q-values), gzip over a threshold |
| `session` | signed session cookie (HMAC-SHA256, server-checked expiry, constant-time verify) |
| `session_store` | server-side sessions: an opaque id in the cookie, data in any `cache.Cache` |
| `csrf` | double-submit token; safe methods exempt |
| `bearer` | bearer-token auth; the identity lands in the request extensions |
| `metrics` | counters, an in-flight gauge, and a latency histogram |

Put the request id layer outside the logger for end-to-end correlation:

```moonbit
let app = app
  .wrap(@mw.request_id())
  .wrap(@mw.logger(config=@mw.LoggerConfig::default().json()))
```

Do not trust a client-supplied id by default. The opt-in
`trust_incoming=true` is for deployments whose trusted reverse proxy replaces
the inbound field. An id can help find logs; it is not an identity credential.

### Localization

`i18n` negotiates `Accept-Language` against a catalog, keeps the chosen locale
in the request, and labels the response so a shared cache does not mix
languages.

```moonbit
let catalog = @i18n.Catalog::new(
  default="en",
  locales=[
    ("en", [("hello", "Hello")]),
    ("zh", [("hello", "你好")]),
  ],
) catch {
  _ => return
}
let app = app.wrap(@i18n.layer(catalog))
let app = app.get("/hello", req => {
  let locale = catalog.locale_of(req)
  @web.Response::text(catalog.message(locale, "hello").unwrap_or("Hello"))
})
```

The layer adds `Vary: Accept-Language` to every answer it handles, including
raised errors and router-synthesized 404/405/400, and `Content-Language` to
every one that carries a body (204 and 304 do not). An
explicit locale set by an outer session or preference layer via
`@i18n.set_locale` wins over the header. Negotiation never answers 406: an
empty, malformed, or entirely refused header yields the default locale, and
`Catalog::message` returns `None` (not the key) when no table defines it.
Plural forms are key choices (`item_one` / `item_other`); there is no CLDR
formatting or interpolation engine.

### Static files

```moonbit
let app = app.get("/static/{path:*}", @files.files(
  @files.FilesConfig::new("/srv/www"),
  prefix="/static",
)) catch { _ => return }
```

Ranges, `ETag`/`Last-Modified` conditionals, directory index files, a MIME
table, and traversal protection are included. `..` segments are rejected after
percent-decoding, along with backslashes and NUL bytes. A file larger than
`FilesConfig.stream_threshold` (default 1 MiB) is streamed in 64 KiB chunks
instead of buffered, and a range longer than the threshold is streamed too; a
streamed response is not compressed.

### Embedded assets

Compile resources into the binary instead of shipping a directory next to it.
`scripts/resource_pack` turns a source directory into `generated*.mbt` source
that builds a `Pack`; its bytes and identity travel with the artifact.

```moonbit
let app = app.get(
  "/assets/{path:*}",
  @resource.pack_handler(assets, prefix="/assets"),
) catch { _ => return }
println(assets.digest())            // the build's resource identity
let css = assets.get("app.css")     // Entry? with content and content-type
```

The generator is a repository tool, run on the source directory and its output:

```sh
sh scripts/resource_pack.sh examples/resource_demo/assets examples/resource_demo
```

`Entry::new` derives each entry's content digest, and `Pack::new` sorts the
entries and computes one pack digest, so `Pack::get` is an O(log n) lookup and
`Pack::digest` is O(1). CI regenerates the example's pack on every build; a
stale or hand-edited `generated*.mbt` fails the formatting gate.

It mirrors `files()` for path sanitizing, misses, ETags, conditional requests,
and single ranges, but declares these differences on purpose:

- No `Last-Modified`: compiled bytes have no modification time, so
  `If-Modified-Since` and `If-Unmodified-Since` are ignored.
- A multipart `Range` request falls back to the full `200` body
  (`multipart/byteranges` is not generated); `files` answers a `206` multipart.
- No directory index or listing: a path that names no entry is a `404`.
- A non-GET/HEAD method is a `405` with `Allow: GET, HEAD` at the handler layer.

Keep an embedded pack small (the generator caps one resource at 2 MiB, the pack
at 8 MiB, and the entry count at 4000; aim for about 1 MiB in total). Beyond
that, serve the files from disk with `files()`.

### WebSockets

```moonbit
let app = app.get("/ws", req => {
  let key = @ws.validate(req) catch {
    _ => return @web.Response::text("not a websocket upgrade").status(400)
  }
  let deflate = @ws.negotiate(req)
  @ws.accept(req, key, deflate?, async fn(conn) {
    while conn.recv() is Some(message) {
      conn.send_text(@utf8.decode_lossy(message.payload))
    }
  })
}) catch { _ => return }
```

`accept` builds the `101` response, negotiates `permessage-deflate` when the
client offers it, and runs your loop over the upgraded connection.

### Server-Sent Events

```moonbit
let event = @sse.Event::new(data="{\"tick\":1}", kind="tick", id="1")
event.encode()   // "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"
```

### Sessions, security, and auth

```moonbit
let secret = @util.crypto_random(32).unwrap_or(@utf8.encode("dev-only"))
let config = @middleware.SessionConfig::new(secret=secret)
app.wrap(@middleware.session(config=config))
```

The signed cookie is **signed, not encrypted**: the payload is visible, so store
only an identifier or non-sensitive state. For larger or revocable sessions, use
`session_store` over an LRU or Redis cache, and put `security_headers`,
`csrf`, and `bearer` in the stack as well.

```moonbit
let store_config = @middleware.SessionStoreConfig::default().ttl(3600L).unwrap_or(
  @middleware.SessionStoreConfig::default(),
)
app.wrap(@middleware.session_store(cache, config=store_config))
```

`SessionStoreConfig::ttl` accepts only a positive lifetime. `session_store`
also sets `SESSION_ID_KEY` for the session a request was loaded under: it is
load-time identity, stale after a write (the id rotates), and it is a
bearer-equivalent credential, so never log it. A logout must both revoke the
record (`revoke_session`) and clear the cookie itself with a `Set-Cookie` that
carries `Max-Age=0`; the middleware does not clear a cookie on revoke, and the
snippet below only revokes:

```moonbit
match req.extensions().get(@middleware.SESSION_ID_KEY) {
  Some(sid) => @middleware.revoke_session(cache, sid)
  None => ()
}
```

Revocation is best effort and only as reliable as the cache behind it: an
in-process LRU revokes only within its process, so use a shared backend such as
Redis when the revoke must be seen by every process. Idle timeouts and per-user
session lists are the application's own state, keyed by an application login id
inside the opaque payload, not by the rotating session id.

Password hashing lives in `util`:

```moonbit
let stored = @util.hash_password("correct horse battery staple")
let ok = @util.verify_password("correct horse battery staple", stored)
```

### TLS, HTTP/2, and HTTP/3

```moonbit
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

- **No build-time OpenSSL.** `libssl` is resolved with `dlopen` at first use.
- **One port, many protocols.** With `http2` on (the default), ALPN serves
  HTTP/2 over TLS, and the plaintext listener sniffs the HTTP/2 preface for h2c.
- **HTTP/3 is opt-in.** `@server.run_h3` binds `libquiche` at run time
  (`SHANHAI_QUICHE_LIB` or the system loader). A host without it still serves
  HTTP/1.x and HTTP/2.

### Data: SQL, Redis, and cache

```moonbit
let conn = @db.Conn::memory()
defer conn.close()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)")
let insert = conn.prepare("INSERT INTO users (name) VALUES (?)")
defer insert.finalize()
insert.execute([@db.Text("ada")])
```

SQLite and PostgreSQL share the portable `Value` model and bind parameters;
MySQL/MariaDB has its own `Conn`, whose parameters are `Array[String]` and whose
values are escaped and interpolated client-side. It does not use `Value` or the
query builder. Redis, a cache trait (`Lru` and `RedisCache`), typed row
decoding, and versioned SQL migrations round out the data layer.

```moonbit
let conn = @redis.Conn::connect(host="127.0.0.1", port=6379) catch { _ => return }
@redis.set(conn, "greeting", "hello", ex=60L)
```

### Object storage

```moonbit
let store = @storage.Local::new(root="/var/lib/app/uploads")
@storage.Storage::put(store, "avatars/7.png", png)
```

Swap in `@storage.S3` for MinIO, R2, B2, or S3 with the same `&Storage`
interface — no handler changes. The client implements SigV4, multipart upload,
and presigned URLs.

### Observability

To serve Prometheus text, run the returned app: both `wrap` and `try_get`
return a new app. Make a request to an existing route before fetching
`/metrics` to see its count. See the [checked example](observe/README.mbt.md).

```moonbit
let registry = @observe.Registry::new()
let app = app
  .wrap(@observe.metrics(registry))
  .try_get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
```

```moonbit
// Or push OTLP/HTTP JSON to a collector
@observe.export_metrics(registry, config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/metrics",
))

// Trace requests: join a W3C traceparent and buffer server spans
let buffer = @observe.SpanBuffer::new()
let app = app.wrap(@observe.tracing(buffer)).wrap(@middleware.logger())
@observe.export_spans(buffer.drain(), config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/traces",
))
```

Tracing must be wrapped outside the logger so `Trace::of_request` can see the
server span. A span covers the middleware chain and the handler after dispatch;
pre-dispatch phases and the 400/408/413/417/431 early exits are outside the
trace.

The access logger emits one line per request:

```
GET /users/42 200 3ms 31B id=6f0a...
```

### HTTP client

```moonbit
let client = @client.Client::new()
defer client.close()
let response = client.send(@client.Request::new(verb="GET", url="https://example.com/"))
println(response.status)
println(response.text())
```

Connection pooling, redirect following with RFC 9110 method rewriting, and a
per-host cookie jar are built in.

---

## Configuration and deployment

[Production readiness checklist and release gates](docs/PRODUCTION-READINESS.md)

In a POSIX shell, change to the `my-service/` project generated in
[Quick start](#quick-start). Build and run the native release of `my/service`
on loopback. If your module name or build output location differs, use the
executable path printed by `moon build`.

```bash
moon build . --target native --release
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT="${SHANHAI_PORT:-8080}" \
SHANHAI_MAX_CONNECTIONS=2048 \
  ./_build/native/release/build/my/service/service.exe
```

| Variable | Meaning | Accepted |
|---|---|---|
| `SHANHAI_HOST` | bind address | any non-empty string |
| `SHANHAI_PORT` | bind port | `1..65535` |
| `SHANHAI_MAX_CONNECTIONS` | connection cap | `>= 1` |
| `SHANHAI_HEAD_TIMEOUT_MS` | head deadline | `>= 1` |
| `SHANHAI_BODY_TIMEOUT_MS` | body deadline | `>= 1` |
| `SHANHAI_IDLE_TIMEOUT_MS` | keep-alive idle deadline | `>= 1` |
| `SHANHAI_REUSE_PORT` | share the port across processes | `1` or `true`; any other value is false |
| `SHANHAI_SHUTDOWN_TIMEOUT_MS` | hard deadline for a graceful drain | `>= 0`; `0` disables the deadline (default `30000`) |

**Workers.** MoonBit's async runtime is single-threaded and cooperative, so one
process uses one core. `SHANHAI_REUSE_PORT=1` lets N processes bind the same
port, and the kernel distributes connections — no shared state, no lock. Run one
process per core.

In code, `Config::from_env(base~)` reads the same variables, raising a clear
`StartError` for a malformed value.

---

## Limits and defaults

Every parser takes an explicit limit; defaults live in one place per package.

| Area | Default | Source |
|---|---|---|
| Request head | 16 KiB | `http.default_limits.head` |
| Header fields | 100 | `http.default_limits.fields` |
| Header line | 8 KiB | `http.default_limits.line` |
| Request body (buffered or streamed) | 2 MiB | `server.default_body_limit` |
| Head / body / idle timeouts | 10 s / 30 s / 15 s | `server.Config` |
| WebSocket payload | 64 KiB | `ws.frame.default_limits` |
| Max connections | 1024 | `server.Config` |
| Gzip threshold | 512 bytes | `middleware.CompressConfig` |

For HTTP/1.x, the server can reject a `Content-Length` above the body limit
from the headers alone, returning `413` before `100 Continue`. For chunked
uploads it checks the cumulative decoded size as it reads. An over-limit
read results in `413` if the error is allowed to propagate. The cap applies
to buffered and streamed requests; override it with `body_limit=` at route
registration.

A head over its size cap is `431`; a head that stalls past the deadline is `408` (or a silent close if nothing was buffered). A
message framed with both `Content-Length` and `Transfer-Encoding` is rejected —
that ambiguity is request smuggling.

---

## Protocol support

| Version | State |
|---|---|
| HTTP/1.0 | Supported: keep-alive off by default, close-delimited bodies, no chunked framing |
| HTTP/1.1 | Supported: chunked, keep-alive, pipelining, `Expect: 100-continue` |
| HTTP/2 | Supported over TLS (ALPN `h2`) and cleartext (h2c); HPACK, flow control, `SETTINGS`/`GOAWAY`/`RST_STREAM` |
| HTTP/3 (QUIC) | Supported over QUIC via `libquiche`; verified end to end with `aioquic` |
| WebSocket | RFC 6455, including `permessage-deflate` (RFC 7692) |

A version is only marked supported when it has a test against a real client.
HTTP/2 is checked with `curl --http2` and Python's `hyper-h2` on every push;
HTTP/3 with `aioquic`, locally and in CI on a runner that provides
`libquiche` (the CI `h3` job exits green without it, so a bare runner proves
nothing about HTTP/3); HTTP/1.x with the scripted-transport driver tests and
the raw-socket DoS harness. `curl` is used only for the HTTP/2 (TLS + ALPN)
path.

---

## Architecture

```
             ┌──────────────────────────────────────────────┐
             │                  server/                     │
             │  TCP/TLS accept loop · HTTP/1.x, 2, 3 driver  │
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
        │ router · files · ws ·  │      │ middleware · observe ·│
        │ sse · http2 · quic     │      │ util · cache          │
        └────────────────────────┘      └───────────────────────┘
```

Layering is one-directional: `http` knows nothing of `web`; `web` knows nothing
of `server` and learns nothing about which protocol carries a request; only
`server` opens a listening socket. A package import that points up the ladder is
a review blocker. The pure packages (`http`, `router`, `util`, `files`, `sse`,
`template`, `http2`, `validation`, `web`, `i18n`, `resource`) compile to `wasm`;
`ws` needs `util/deflate` (zlib) and stays native, as do the server and the data
layer.
The outbound clients (`redis`, `db/postgres`) open their own connections; they
are not on the serving path.

---

## Packages

| Package | What it is | Depends on |
|---|---|---|
| `http/` | HTTP/1.x wire types and pure codecs: methods, statuses, headers, head parsing, body framing, chunked coding, HTTP-date, cookies, forms, multipart, percent coding, query strings | util |
| `http2/` | HTTP/2 wire protocol: HPACK (static + dynamic + Huffman), framing, flow control, stream state | util |
| `router/` | Pattern compilation (`/users/{id}`, `/files/{path:*}`) and a precedence-aware route table | stdlib only |
| `util/` | clock, random tokens, SHA-1/256, HMAC, PBKDF2, scrypt, password hashing, deflate, request-scoped extensions | stdlib only |
| `web/` | the framework layer: `App`, `Route`, `Service`, `Layer`, extractors, guards, `HttpError`, `Response` | http, router, util |
| `server/` | the async TCP/TLS accept loop and HTTP drivers (1.x, 2, 3), with keep-alive, pipelining, and limits | http, http2, quic, web, server/tls, util |
| `server/tls` | server-side TLS: a self-contained OpenSSL binding driven by memory BIOs | http + C stub |
| `files/` | static file serving: ranges, ETags, conditionals, listings, traversal protection | http, web, util |
| `resource/` | embedded resource packs: entry table, build digest, and a handler that reuses the `files` semantics | files, http, web, util |
| `ws/` | WebSocket: frame codec, handshake, message assembly, ping/pong, close, `permessage-deflate` | http, web, util |
| `sse/` | Server-Sent Events framing and a streaming writer | http, web |
| `middleware/` | logging, CORS, gzip, sessions, session store, security headers, CSRF, bearer auth | http, web, util, cache |
| `observe/` | metrics registry with Prometheus text, OTLP export, and a metrics middleware; W3C/OTLP tracing with a bounded span buffer | web, util |
| `i18n/` | `Accept-Language` negotiation, a message catalog with fallback, and a request-scoped locale layer | http, web, util |
| `db/` | SQL: `dlopen` SQLite driver, portable `Value`, ordered `Row`, bounded pool, safe query builder, typed `Table` CRUD, checksummed migrations | util + C stub |
| `db/postgres/` | PostgreSQL protocol v3: SCRAM-SHA-256, extended query with `$n` parameters, typed named rows, transactions/savepoints, bounded async pool, TLS, SQLSTATE errors | db, util |
| `db/mysql/` | MySQL/MariaDB over `dlopen`'d `libmariadb`; text protocol, NULL distinct from `''`, connect/read/write timeouts | stdlib + C stub |
| `redis/` | Redis client in pure MoonBit: RESP codec, typed commands, a pool | stdlib |
| `cache/` | a cache trait with a bounded LRU and a Redis backend, plus `get_or_load` | redis, util |
| `storage/` | object storage: a local backend and an S3 client with SigV4, multipart, presigned URLs | http, util |
| `template/` | HTML rendering that escapes by default | stdlib only |
| `validation/` | value rules as plain functions: the `Violation` record and a versioned `422` envelope | stdlib only |
| `client/` | an HTTP client with pooling, redirects, and cookies | util |
| `quic/` | HTTP/3 over QUIC: a `libquiche` binding plus a self-contained UDP socket | libquiche at run time |
| `integrations/` | the seam between layers that must not import each other; maps driver and pool errors to HTTP | db, db/mysql, db/postgres, web |

Each package has a `README.mbt.md` that `moon doc` renders — the first place to
look for that package's public surface.

---

## Examples

| Example | Shows |
|---|---|
| `examples/hello` | a text route, a JSON route with a path parameter |
| [`examples/tasks`](examples/tasks/README.md) | authenticated JSON CRUD, typed SQLite access, migrations and probes |
| `examples/https` | the same service over TLS with a PEM certificate |
| `examples/middleware` | logging, CORS, compression, sessions, metrics |
| `examples/websocket` | an echo server with `permessage-deflate` |
| `examples/h2` | cleartext HTTP/2 and multiplexing |
| `examples/h3` | HTTP/3 over QUIC |
| `examples/vhost` | virtual hosts: two names on one TLS listener, per-host certificate (SNI), and a `HostGuard` route group |
| `examples/storage` | object storage behind a `&Storage` dependency |
| `examples/demo-notes` | a session login, an HTML page, and a JSON API under a route group, built only from the public API |
| `examples/resource_demo` | assets compiled into the binary and served by `pack_handler`, with a `verify` mode |

Run one with `moon run examples/<name> --target native`.

---

## Testing and quality gates

Use [`shanhai/testkit`](docs/TESTING.md) to exercise application routes and
middleware without opening a socket. Keep separate integration tests for
wire protocols and real backing services.

```bash
moon test   --target native
moon test   --target native --release
moon check  --target native --deny-warn
moon check  --target wasm --deny-warn
moon fmt --check
python3 scripts/load/tasks_smoke.py   # build and exercise the generated backend
```

CI enforces more than unit tests:

- **Documentation gate.** Every compiling code block in the README and `docs/`
  is mirrored in `examples/doc_snippets`, so a doc that stops matching the API
  fails the build.
- **Byte-exact codec tests.** Parsers assert on serialized bytes, and every
  parser is fed input split at awkward boundaries (`Incomplete`, never a wrong
  answer).
- **Scripted transports.** The real connection loop is driven over an in-memory
  byte queue, covering keep-alive, pipelining, chunked bodies, and `400`s.
- **Interop jobs.** HTTP/2 with `curl` and `hyper-h2`, WebSocket with the
  Python `websockets` library, HTTP/3 with `aioquic` when the runner provides
  `libquiche` (`SHANHAI_QUICHE_LIB`); the HTTP/3 job reports a skip, not a
  pass, when the library is absent.
- **DoS resistance.** A smoke harness opens trickling heads, stalled bodies, and
  idle connections, then asserts a healthy request still gets `200 OK`.

---

## Coming from actix-web

| actix-web | Shanhai |
|---|---|
| `#[get("/")]` | `app.get("/", handler)` (no macros; MoonBit has none) |
| `Handler<Args>` + `web::Path<T>` | one handler shape; `req.param` / `param_typed` |
| `web::Json<T>` | `let v : T = req.json()` |
| `App::data::<T>()` | a route factory over a `&Deps` parameter |
| `wrap(mw)` | `wrap(layer)`, **first wrap is outermost** (actix is the reverse) |
| `awc` | `shanhai/client` |

Read [docs/EXTRACTORS.md](docs/EXTRACTORS.md) for why the handler model differs,
and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the layer graph and request
lifecycle.

---

## Contributing

Read [CONVENTIONS.md](CONVENTIONS.md) first — it is short and it is enforced.
The one rule that surprises people: **no third-party MoonBit packages.** If the
standard library is missing something, build it here and propose upstreaming it
separately.

Before opening a pull request:

```bash
moon fmt --check
moon check --target native --deny-warn
moon test  --target native
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full workflow, and
[SECURITY.md](SECURITY.md) for the security policy.

---

## Roadmap

Version 1.0 ships HTTP/1.0 through HTTP/3, WebSocket compression, an HTTP client,
SQLite/PostgreSQL/MySQL, Redis, cache, migrations, S3 storage, OpenTelemetry,
and password hashing. See [docs/ROADMAP.md](docs/ROADMAP.md) for the phased plan
and the deliberately deferred items (proc-macro routing, a generic
`Handler<Args>`, actor integration, OpenAPI generation).

Companion documents:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — layer graph, request lifecycle, key types.
- [docs/PROTOCOL.md](docs/PROTOCOL.md) — exact HTTP, WebSocket, and TLS behavior.
- [docs/EXTRACTORS.md](docs/EXTRACTORS.md) — extraction without `Handler<Args>`.
- [docs/DATABASE.md](docs/DATABASE.md) — driver shape, pools, cache, migrations.
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — measured throughput and budgets.
- [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) — versioning and platform support.

### Editor and agent support

The repository ships three skills under `skills/` and a Claude Code plugin
manifest:

| Skill | Use it when |
|---|---|
| `shanhai-web-framework` | building a service: routes, middleware, TLS, static files |
| `shanhai-router` | a route does not match, or a precedence question |
| `shanhai-testing` | writing or fixing tests for Shanhai |

---

## License

Apache-2.0. See [LICENSE](LICENSE).
