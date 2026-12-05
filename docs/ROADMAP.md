# Shanhai Roadmap

The plan is organized by *shippable phases*, each of which leaves the framework
usable and tested. Phase 1 is complete; later phases are ordered so that each
one can ship without breaking the previous.

## Phase 1 — HTTP/1.1 core (complete)

| Area | Deliverable | State |
|---|---|---|
| Wire types | method, status, headers, version, request, response | done |
| Head parsing | request line + fields, limits, CRLF handling | done |
| Body framing | `Content-Length`, chunked, conflict rejection | done |
| Dates | IMF-fixdate, RFC 850, asctime parse and format | done |
| URI | percent coding, query parsing | done |
| Router | pattern compile, precedence, 405/404 | done |
| Framework | `App`, `Route`, `Service`, `Layer`, `HttpError`, `Response` | done |
| Server | TCP accept loop, keep-alive, pipelining, limits | done |
| Static files | ranges, ETags, conditionals, listings, traversal guard | done |
| WebSocket | frame codec, handshake, message assembly | done |
| SSE | event framing and streaming writer | done |
| Sessions | signed cookies, constant-time verification | done |
| CORS | preflight, origin policy, credentials | done |
| Compression | gzip negotiation with q-values | done |
| Observability | metrics registry + Prometheus text, access log | done |
| TLS | own OpenSSL binding via memory BIOs, HTTPS e2e verified | done |
| Tests | 186 tests, scripted-transport driver tests | done |

**Exit criteria met:** a service with routes, JSON, static files, HTTPS, CORS,
sessions, compression, and metrics runs and answers correctly under `curl`;
`moon check --deny-warn` is clean on native and wasm-gc.

## Phase 2 — Extraction ergonomics and multipart

- **Typed handler adapters.** `@web.handler1`, `handler2`, … wrappers that make
  extractor parameters explicit in the signature without a generic arity
  trait, plus typed `Path[T]`, `Query[T]`, `Form[T]` wrappers.
- **Multipart.** A streaming `multipart/form-data` parser with part and total
  byte limits, file-part metadata (filename, content-type), and a buffered
  convenience API. Owned codec in `http/multipart/`, not a dependency.
- **Form bodies.** `application/x-www-form-urlencoded` decoding into typed
  structs, reusing the query decoder.
- **Cookie parsing.** A full `Cookie`/`Set-Cookie` codec in `http/cookie.mbt`,
  with attribute formatting and parsing, replacing the ad-hoc `Set-Cookie`
  strings in `middleware/session.mbt`.
- **Route introspection.** A build-time-safe route listing (`App::routes()`) for
  docs and the `shanhai routes` diagnostic.

## Phase 3 — Streaming and backpressure

- **Streaming request bodies.** Expose the connection reader to handlers instead
  of buffering every body, with a `Payload` type implementing the async reader
  contract.
- **Streaming responses.** `Response::stream(async (&BodySink) -> Unit)` wired
  into the driver with chunked encoding; SSE uses it directly.
- **Multipart streaming** on top of the streaming body.
- **Timeouts.** Per-request deadlines, idle keep-alive timeouts, and
  slow-loris protection with configurable limits.

## Phase 4 — Production operations

- **Graceful shutdown.** Stop accepting, drain in-flight requests, then close.
- **Multiple workers.** MoonBit's async runtime is single-threaded and
  cooperative; a worker model needs either `SO_REUSEPORT` across processes
  (simplest, no shared state) or a shared listener. Document the tradeoff and
  ship the process-per-port option first.
- **Structured logging.** Replace the plain access-log line with a configurable
  formatter (JSON lines, custom fields) and integrate request ids end to end.
- **Metrics expansion.** Histograms for latency (fixed buckets chosen by the
  exporter), per-route labels, and an optional OpenTelemetry exporter.
- **Configuration.** Env-var and file-based configuration for host, port, TLS
  paths, limits, and worker count.

## Phase 5 — Protocol breadth

- **HTTP/2.** HPACK, stream multiplexing, flow control. This is the largest
  single piece and only worth starting once HTTP/1.1 is production-proven.
- **HTTP/3.** Out of scope until a QUIC implementation exists in the standard
  library or is built here.
- **WebSocket extensions.** `permessage-deflate` (RFC 7692) on top of the frame
  codec.
- **Client.** A `shanhai-client` with connection pooling, redirects, and cookie
  jars. actix separates this (`awc`); so should Shanhai.

## Phase 6 — Batteries

- **Templates.** An HTML template engine with compile-time checks, following the
  "escape by default" rule.
- **Auth.** Password hashing (argon2/scrypt), bearer-token middleware, and
  pluggable session stores (in-memory, file, external).
- **CSRF.** Double-submit tokens tied to the session cookie.
- **Graceful defaults.** Security headers (`CSP`, `HSTS`, `X-Content-Type-Options`,
  `Referrer-Policy`) as a `default_headers` middleware.
- **OpenAPI.** Route metadata to an OpenAPI document, driven by the typed
  extractors from Phase 2.

## Deliberately not planned

- **Proc-macro routing sugar** (`#[get("/")]`). MoonBit has no user-defined
  attribute macros. Registration API only.
- **A generic `Handler<Args>` trait.** Not expressible; see the extractor
  adapters instead.
- **Actor integration** (actix-web-actors). Deprecated upstream, and MoonBit's
  async model does not need it.

## Quality gates per phase

Every phase must satisfy, before it is declared done:

1. `moon check --deny-warn` clean on `native` and `wasm-gc`.
2. `moon test --target native` green, including a driver test for any new
   protocol behavior.
3. Byte-exact tests for any new codec; truncation tests for any new parser.
4. Example added or updated under `examples/`.
5. README and package documentation updated in the same change.
6. `CHANGELOG.md` entry.
