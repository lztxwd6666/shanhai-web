# Architecture

## Why Shanhai exists

MoonBit has a usable async runtime, an HTTP client, and enough of a standard
library to write a server. It does not have a complete web framework. Shanhai
provides one: a fast HTTP/1.1, HTTP/2, and HTTP/3 server with typed extractors,
guards, a composable service stack, and the pieces a real service needs in one
place — SSE, CORS, signed sessions, metrics, and a static-file server.

Two constraints shaped every decision:

1. **MoonBit's trait system is smaller than Rust's.** No generic traits, no
   associated types, no impls for function types. Anything modeled on
   `Handler<Args>` has to be redesigned, not ported.
2. **The web ecosystem is thin and young.** depending on a package for HTTP
   framing would put the framework's correctness in someone else's API churn.
   Shanhai implements its own codecs.

## Layer graph

```
server ──> web ──> http ──> util
  │         │        ^
  │         ├──> router
  │         └──> util
  ├──> server/tls
  ├──> http2, quic
  │
  ├──> client ──> http, http2, sse, util, server/tls
  ├──> files ──> http, web, util
  ├──> resource ──> files, http, web, util
  ├──> ws    ──> http, web, server, util, util/deflate
  ├──> sse   ──> http, web
  ├──> middleware ──> http, web, util, cache
  ├──> i18n     ──> http, web, util
  └──> observe ──> http, web, util
```

`http` depends only on `util`, the shared base. `web` depends on `http`,
`router`, `util`. `server` is the only package that opens a listening socket,
and it depends on `web` (to call handlers), `http2`, `quic`, and `server/tls`
(to wrap sockets). The outbound `client` and `ws` packages also depend on
`server` for the shared verified TLS transport helper; `redis` and `db/*` open
their own connections and are not on the serving path.

## The request lifecycle

```
1. accept          server/accept.mbt      serve_connections (closes the listener before draining)
2. buffer          server/conn.mbt        Connection::fill
3. parse head      http/parse.mbt         parse_head -> Request
4. read body       http/body.mbt + server/conn.mbt  framing_of + read_body/read_chunked
5. resolve         web/app.mbt            App::resolve -> Resolved
6. middleware      web/app.mbt            run_layer (outside-in)
7. handler         user code              async (Request) -> Response
8. write           server/conn.mbt        write_response
9. keep-alive?     http/request.mbt       wants_close, Connection header
```

Each step is independently testable. Step 3 is tested against byte arrays; step
5 and 6 against constructed requests; steps 1, 2, 4, and 8 against a scripted
transport.

## Key types

| Type | Package | Role |
|---|---|---|
| `Request` | `http` | parsed head + body |
| `Response` | `http` | status + headers + `Body` enum |
| `Headers` | `http` | ordered, case-insensitive field list |
| `Pattern` / `rank_by_static_prefix` | `router` | compiled patterns and the one precedence rule |
| `App` | `web` | routes + layers + fallback |
| `Service` | `web` | named handler, error-to-response conversion |
| `Layer` | `web` | middleware unit |
| `HttpError` | `web` | the one error type |
| `Connection` | `server` | per-socket byte buffer and read/write helpers |
| `Transport` | `server` | plaintext or TLS byte stream |
| `Conn` | `server/tls` | pumped OpenSSL connection |
| `Context` | `server/tls` | certificate + key + OpenSSL context |

## Design decisions

### Pull parsers, not state machines

`http.parse_head` takes a byte prefix and returns `Complete(req, consumed)` or
`Incomplete`. The server keeps a growable buffer and re-runs the parser as data
arrives. Re-parsing the head is O(head size) and bounded by the 16 KiB head
limit, so the simplicity costs nothing measurable, and every parser test is a
one-liner over a fixed array.

### One handler shape

See [EXTRACTORS.md](EXTRACTORS.md). The short version: `async (Request) ->
Response`, with extraction as methods; a raised `HttpError` becomes the matching
response at the framework's single conversion point.

### Tracing covers dispatch, not accept

`observe.tracing` is an ordinary `Layer`, so a server span covers the middleware
chain and the handler **after dispatch**. The phases before
dispatch — head parsing, routing and guards, body reading, and the
400/408/413/417/431 early exits — are **pre-dispatch** and produce no span;
covering them would require the server drivers to pass an arrival time into
`Request`, which the server dimension owns. Wire-level outcomes are observed
separately: `server.Config::request_observer` reports one `RequestOutcome` per
completed response, including pre-dispatch early responses and streaming
completion, with `middleware.logger_observer` and
`observe.request_metrics(registry)` as adapters. Tracing remains dispatch-only.

Trace context travels in `Request.extensions`, the only request-scoped channel
the framework has. `Trace::of_request` reads `extensions["traceparent"]` only,
so the tracing layer must be **outside the trace-aware access logger**.
`logger_with_trace_context` reads context at entry; a logger wrapped outside
tracing does not read the header as a fallback. The layer never writes `extensions["request-id"]`;
that key belongs to logging.

### Explicit limits

Every parser takes its limits as a value (`http.Limits`, `ws.Limits`,
`BodySink` caps). There are no globals and no compile-time knobs. A service can
lower a limit per route without a new server.

### The server owns streaming

Handlers return a `Response`. The body is either the fixed bytes it carries or,
for a streaming response, a producer the server runs after the head is written
(`Response::stream` + `BodySink`; `Response::upgrade` for a protocol takeover).
Keeping the producer out of the handler's return value means every handler is
trivially testable, and the server alone decides when to flush.

### TLS is Shanhai's

`server/tls` speaks to OpenSSL directly through memory BIOs. It does not use
`moonbitlang/core/async/tls` because that package exposes no public server-side
API. The binding is `dlopen`-based, so the build has no OpenSSL dependency;
only the running host needs `libssl`.

## Data access

`db/` is a SQLite driver and the template for the rest: `dlopen`-based binding,
prepared statements, one portable `Value` type, and `Int64` handles across the C
boundary. PostgreSQL (wire protocol v3) and MySQL/MariaDB (`dlopen`'d
`libmariadb`) ship beside it, and Redis is a pure-MoonBit RESP client; see
[DATABASE.md](DATABASE.md).

The rule that keeps them honest: **drivers speak the database's native
interface, the pool belongs to the application, and values are always bound.**
The driver never knows about the request lifecycle, and no SQL ever interpolates
a value.

## What is deliberately missing

- **Proc macros.** MoonBit has none; routes are registered in code.
- **A macro-driven ORM.** MoonBit has no proc macros, so an entity mapper that
  derives columns from a struct cannot exist. What ships instead is a typed
  CRUD layer (`db.Table`, `db/postgres.PgTable`): the caller names the table,
  key column, columns, and decoder once, and gets `find`/`list`/`count`/
  `insert`/`update`/`delete` with validated identifiers and bound values. That
  is typed CRUD over the query builder, not an ORM — no lazy loading, no
  identity map, no relation graph.
- **Automatic OpenAPI inference.** Explicit OpenAPI 3.0.3 document builders
  ship for named routes (including schema components, media declarations,
  response headers and a route-coverage audit), but the framework never
  reflects handler signatures or infers schemas; metadata stays explicit.

HTTP/2 and HTTP/3 are **not** missing: `http2/` (HPACK, framing, flow control)
and `quic/` (a `libquiche` binding) ship, and `server/` dispatches all three
protocols. `client/` also ships; a client is an ordinary package here, not a
dependency a server user is forced to take.
