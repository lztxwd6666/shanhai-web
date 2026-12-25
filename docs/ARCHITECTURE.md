# Architecture

Shanhai is a web framework for MoonBit. It includes an HTTP/1.1, HTTP/2 and
HTTP/3 server, typed extractors, middleware, a routing layer, and the supporting
pieces a service tends to need: SSE, CORS, sessions, metrics, static files and
an HTTP client. Everything in the framework is built on `moonbitlang/core`; no
third-party MoonBit package is imported.

Two constraints shaped the design. MoonBit's trait system is smaller than
Rust's: there are no generic traits, associated types or trait implementations
for function types, so ideas based on a generic `Handler<Args>` do not translate
directly. The web ecosystem is also still young, so the protocol codecs live
here instead of depending on another package's API.

## Package dependencies

The runtime dependency graph is deliberately shallow. This is what each
package imports when it is compiled as a library (test-only dependencies are
left out):

```
web            -> http, router, util, validation
server         -> http, http2, quic, web, util, server/tls
client         -> http, http2, sse, util, server, server/tls
ws             -> http, server, web, util, util/deflate
sse            -> http, web
files          -> http, web, util
resource       -> files, http, util, web
middleware     -> http, observe, web, util, cache, redis
observe        -> http, web, util
i18n           -> http, util, web
openapi        -> http, router, validation, web
cache          -> redis
storage        -> http, util
db/mysql       -> db, db/schema_codegen, validation
db/postgres    -> db, db/schema_codegen, util, validation
db/sqlite_codegen -> db, db/schema_codegen
template       -> util
testkit        -> http, web
integrations   -> db, db/mysql, db/postgres, web
http2          -> http
```

These packages have no Shanhai runtime dependencies of their own: `http`,
`router`, `validation`, `util`, `util/deflate`, `quic`, `db/schema_codegen`
and `redis`. The Redis client is pure MoonBit. `quic` is a binding to
`libquiche`; `util/deflate` wraps zlib for native builds, and
`db/schema_codegen` only handles schema source generation.

`server` owns the listening sockets and request lifecycle. It binds TCP
listeners and, for HTTP/3, a UDP listener through `@quic.UdpServer`, then
dispatches HTTP/1.x, HTTP/2 and HTTP/3 requests into `web`. `client` and `ws`
use `server` for the verified TLS transport helper. `redis` and the database
drivers open their own connections and are not part of the serving path.

Some packages also have test-only imports, for example `server` tests import
`middleware` and `observe`, and `client` tests use `web` and `http`. Those do
not change the runtime dependency list.

## Request lifecycle

```
1. accept          server/accept.mbt      serve_connections (closes the listener before draining)
2. buffer          server/conn.mbt        Connection::fill
3. parse head      http/parse.mbt         parse_head -> Request
4. read body       server/conn.mbt        read_body / server/upload.mbt read_chunked
5. resolve         web/app.mbt            App::resolve -> Resolved
6. middleware      web/app.mbt            run_layer (outside-in)
7. handler         user code              async (Request) -> Response
8. write           server/conn.mbt        write_response
9. keep-alive?     http/request.mbt       wants_close, Connection header
```

Each step can be tested on its own. Head parsing is fed byte arrays; route
resolution and middleware are tested against constructed requests; accept,
buffering, body reading and response writing are exercised with
`server.ScriptedTransport`.

## Key types

| Type | Package | Role |
|---|---|---|
| `http.Request` | `http` | Parsed request head and body on the wire |
| `web.Request` | `web` | Framework request: wraps `http.Request`, adds path parameters, extensions and body extractors |
| `http.Response` | `http` | Status, headers and body on the wire |
| `web.Response` | `web` | Framework response: wraps `http.Response`, adds cookies, streaming, trailers and upgrades |
| `Headers` | `http` | Ordered, case-insensitive header fields |
| `Pattern` / `rank_by_static_prefix` | `router` | Compiled route patterns and the static-prefix precedence rule |
| `App` | `web` | Routes, middleware layers and fallback response |
| `Service` | `web` | Handler with error-to-response conversion |
| `Layer` | `web` | One middleware wrapper |
| `HttpError` | `web` | Error type that maps to an HTTP response |
| `Transport` | `server` | Trait for a plaintext or TLS byte stream |
| `server.Conn` | `server` | Buffered reader/writer over a `Transport` |
| `Connection` | `server` | Per-connection HTTP/1.x buffer and read/write helpers |
| `server/tls.Conn` | `server/tls` | OpenSSL connection driven through memory BIOs |
| `server/tls.Context` | `server/tls` | Certificate, key and OpenSSL context |

## Design decisions

### Pull parsers instead of state machines

`http.parse_head` takes the bytes available so far and returns either
`Complete(req, consumed)` or `Incomplete`. The server keeps a growable buffer
and runs the parser again when more bytes arrive. Re-reading the head costs
time proportional to its size, and the head limit (16 KiB by default) bounds
it, so the code stays simple and tests can feed one byte array. The same idea
applies to chunked bodies, WebSocket frames and HTTP/2 frames.

### One handler shape

Handlers are `async (Request) -> Response` and may raise an error; see
[EXTRACTORS.md](EXTRACTORS.md). Extractors are methods on the request. A
handler that raises `HttpError` is converted to the matching response at a
single point, inside `Service`.

### Tracing starts at dispatch

`observe.tracing` is an ordinary middleware layer, so a server span covers the
middleware chain and the handler after dispatch. Work before dispatch
(parsing, routing, guards, body reading, and early 400/408/413/417/431 replies)
happens outside that span. Wire-level outcomes are reported separately: the
server calls `Config::request_observer` once per completed response, including
early replies and streaming completion. `middleware.logger_observer` and
`observe.request_metrics(registry)` connect that callback to logging and
metrics.

`Request.extensions` is the only request-scoped channel. `Trace::of_request`
reads `extensions["traceparent"]` and nothing else, so the tracing layer must
sit outside the trace-aware access logger. Put `logger_with_trace_context`
outside `tracing` if the log line should carry the context; a logger wrapped
inside tracing will not fall back to the incoming header. The tracing layer
does not write `extensions["request-id"]`; logging owns that key.

### Limits are values

Parsers receive their limits as arguments (`http.Limits`, `ws.Limits`, body
sink caps). There are no global mutable limit settings and no compile-time
switches. A route can lower the body limit without starting another server.

### The server runs streaming bodies

A handler returns a `Response`. The body is either data already in memory or a
stream that the server drives after writing the headers (`Response::stream`
with a `BodySink`). `Response::upgrade` hands the connection to a protocol
such as WebSocket. The producer is not tied to the handler's return value, so
handlers stay easy to test and only the server decides when to flush.

### TLS uses OpenSSL directly

`server/tls` calls OpenSSL through memory BIOs, using a `dlopen` binding so the
build does not link OpenSSL. `moonbitlang/core/async/tls` is not used because
it has no public server-side API. Only the host running the binary needs
`libssl`.

## Data access

`db/` defines the shared `Value` type, table schema traits and filter query
builders. SQLite is the reference driver (`dlopen`'d SQLite, prepared
statements, `Int64` C handles). PostgreSQL speaks wire protocol v3 over a
MoonBit connection. MySQL/MariaDB uses a `dlopen`'d `libmariadb` and encodes
typed parameters on the client side over the text protocol. Redis is a
pure-MoonBit RESP client. See [DATABASE.md](DATABASE.md) for the full API and
limits.

The boundary is the same across the drivers: drivers handle their native
interface, connection pools belong to the application, and SQL text never
splices untrusted values. SQLite and PostgreSQL send typed values through bound
parameters. MySQL/MariaDB encodes typed parameters on the client side and uses
`mysql_real_escape_string` for the legacy string helpers. Application code
should still use the typed helpers rather than assembling SQL strings.

## Deliberate omissions

- **No proc macros.** MoonBit does not have user-defined attribute macros, so
  routes are registered explicitly.
- **No macro-driven ORM.** Instead there is a typed CRUD layer (`db.Table`,
  `db/postgres.PgTable`, `db/mysql.Table`, SQLite composite-key pair tables):
  the caller names the table, key columns and decoder once, then uses
  typed `find`/`list`/`count`/`insert`/`update`/`delete` methods with
  validated identifiers. It is typed CRUD over the query builder, without lazy
  loading, an identity map or relation graphs.
- **No automatic OpenAPI inference.** Explicit OpenAPI 3.0.3 document builders
  exist for named routes, covering schema components, media types, response
  headers, links and a route-coverage audit. The framework never reflects
  handler signatures or infers schemas.

HTTP/2 and HTTP/3 are implemented: `http2/` contains HPACK, framing and flow
control; `quic/` binds `libquiche`; and `server/` dispatches all three
protocols. The HTTP client lives in `client/` and is an ordinary package, not
something imported by the server.
