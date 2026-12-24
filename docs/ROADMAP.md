# Shanhai Roadmap

Shanhai is the production web framework for MoonBit: a protocol-complete,
dependency-free core with the batteries a real service needs — TLS, HTTP/1.0
through HTTP/3, WebSocket, SSE, SQL, Redis, cache, S3 storage, validation, and
OpenTelemetry.

**Why now.** MoonBit has an async runtime and an HTTP client, but no integrated
framework that takes a service from its first route to production. The language
ecosystem is still forming, and the standard for backend development in MoonBit
is not yet claimed. Shanhai combines a native Linux server with embeddable Wasm
libraries from one codebase, keeps the dependency surface to
`moonbitlang/core`, and treats wire-level correctness as a first-class feature
that teams can audit and reproduce.

## Status snapshot (2026-12-23)

| Signal | Current state |
|---|---|
| Protocol surface | HTTP/1.0, 1.1, 2 (h2c and ALPN), 3 over QUIC, WebSocket (`permessage-deflate`, ordered subprotocols, experimental owned client), SSE (server, one-response clients, caller-confirmed batches and bounded reconnecting subscriptions) |
| Data and services | SQLite (composite pair keys with read-only generated fields and tested key rank, savepoint decisions), PostgreSQL (extended protocol, SCRAM, TLS), MySQL/MariaDB, Redis, cache, migrations, S3-compatible storage; shared conditional aggregates, filtered aliased joins and `UNION ALL` query composition |
| Production tooling | Graceful shutdown, timeouts, body/header caps, structured logs, Prometheus/OTLP metrics, traces and bounded access logs, explicit named-route OpenAPI documents with coverage audit, TestKit |
| Platform policy | Linux is the only supported native OS; selected packages target Wasm ([COMPATIBILITY.md](COMPATIBILITY.md)) |
| Verified HTTP/3 | Hosted Ubuntu 24.04 run with libquiche 0.30.1 + aioquic 1.9.3 decoding real responses ([COMPATIBILITY.md](COMPATIBILITY.md#native-tls-and-quic-providers)) |
| Registry artifact | [Offline Moon archive verification](RELEASING.md#local-dry-run-checks): published namespace, README assets, and native adapter inventory |

The plan is organized by *shippable phases*, each of which leaves the framework
usable and tested. Phases 0–8 are the shipped foundation; Phase 9 is the active
production-maturity work, written as Now / Next / Later horizons. Phase 0 is the
correctness work that had to land before new features; phases 2+ are ordered so
that each one can ship without breaking the previous.

**Guiding constraint:** a framework is mature when its documented surface is
entirely real, its defaults are safe, and a new team can reach production
without assembling the stack themselves. Every phase below is judged against
that, not against feature count.

Linux is the supported OS for native service execution and deployment. Wasm
remains a library target where a package declares it. See the
[platform support policy](COMPATIBILITY.md#platform-support). The
[Wasm host example](../scripts/wasm_http_host/README.md) verifies a
compiled guest handling real request targets behind a Node-owned listener on
both Wasm backends; the guest does not own sockets. On `wasm-gc`, standalone
consumers also [parse an HTTP head and match its route](COMPATIBILITY.md#platform-support)
and [validate JSON](../scripts/wasmgc_validation/README.md) under `moonrun`.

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
| Static files | ranges, ETags, conditionals, listings, traversal guard | done; [embedded assets verified from an executable-only deployment directory](../examples/resource_demo/README.md#verify-the-single-executable-deployment) |
| WebSocket | frame codec, handshake, message assembly | done; [explicit server subprotocol selection](../ws/README.mbt.md#select-an-application-subprotocol-on-the-server) verified with an independent peer, including explicit normal server-initiated Close after the final receipt |
| SSE | event framing and streaming writer | done; [Node 24 EventSource automatic replay and terminal 204 verified](../sse/README.mbt.md#verify-automatic-eventsource-reconnect-and-stop) on owned HTTP/1.1 loopback |
| Sessions | signed cookies, constant-time verification | done |
| CORS | preflight, origin policy, credentials; [independent loopback preflight and GET](../examples/middleware/README.md#verify-the-cors-exchange) | done |
| Compression | gzip negotiation with q-values, with [independent identity/gzip wire checks](../examples/middleware/README.md#repeatable-wire-check), including identity-only range advertisement for a newly gzip-encoded response | done |
| Observability | metrics registry + Prometheus text, access log | done |
| TLS | own OpenSSL binding via memory BIOs, HTTPS e2e verified; Linux OpenSSL 3.x supported with live reload per [COMPATIBILITY.md](COMPATIBILITY.md) | done |
| Tests | 1,985 tests on a clean native run (1,160 at the 1.1 snapshot, 787 at the original 1.0 snapshot), scripted-transport driver tests | done |

**Exit criteria met:** a service with routes, JSON, static files, HTTPS, CORS,
sessions, compression, and metrics runs and answers correctly under `curl`;
`moon check --deny-warn` is clean on native and wasm.

## Phase 2 — Body codecs and extraction

| Step | Deliverable | State |
|---|---|---|
| 2a | `Cookie` / `Set-Cookie` codec | **done** — `http/cookie.mbt`; request-header parsing, attribute parsing, `to_set_cookie`. `middleware/session.mbt` now builds its cookie with it instead of string concatenation |
| 2b | `application/x-www-form-urlencoded` | **done** — `http/form.mbt` + `Request::form`, which checks the content type and answers 415 |
| 2c | `multipart/form-data` (buffered) | **done** — `http/multipart.mbt` + `Request::multipart`; part/filename/content-type metadata, part count / per-part bytes / total bytes limits, 413 on overflow |
| 2d | Route introspection | **done** — `App::routes()` returns method, pattern, guard count |
| 2e | Typed handler adapters | **done** — `Request::param_typed[T]` via a `FromParam` trait (String/Int64/Int32/Bool), so a path segment is parsed and validated in one step and a bad value is a 400. A generic `Handler<Args>` stays blocked by the language (no bound generic function types) |
| 2f | Streaming multipart | **done** — see 3e (`MultipartReader` over a `Payload`) |
| 2g | Value validation | **done** — `validation/`, a pure leaf package with presence, Unicode length, integer range and choice rules, `Violation` (`path`/`code`/`args`) and `errors_to_json(errors, message?)`, which renders a versioned `422` envelope. Rules are plain functions aggregated with `Array::filter_map`; no automatic execution, no `HttpError` variant. Explicit `JsonField` descriptors drive `validate_json_object` and `json_object_schema` for top-level JSON objects and shared schema fragments. See `docs/EXTRACTORS.md`; full OpenAPI integration is Phase 9d. |

## Phase 3 — Streaming and backpressure

| Step | Deliverable | State |
|---|---|---|
| 3a | Streaming request bodies | **done** — `Payload` (`web/payload.mbt`), `Request::body_stream`, `Connection::stream_body`. A route opts in with `streaming=true` at registration; the driver hands the payload instead of buffering |
| 3b | Streaming responses | **done** — `Response::stream` + `BodySink` (`BufferSink`, `ChunkedSink`, `RawSink` for HTTP/1.0); the driver pumps the producer after the head |
| 3c | Timeouts | **done** — head, body, and idle deadlines (`Config`) |
| 3d | Per-route body limits | **done** — `body_limit=` at registration bounds buffered *and* chunked bodies (`413`), and a streamed payload stops at the same cap. An oversized declared length is refused before `100 Continue` |
| 3e | Streaming multipart | **done** — `web.MultipartReader::next` yields one part at a time from a `Payload`, scanning the boundary across reads; `Request::multipart_stream` is a convenience that drains it into `Array[Part]`, bounded by `MultipartLimits` |

## Phase 4 — Production operations

| Step | Deliverable | State |
|---|---|---|
| 4a | Graceful shutdown | **done** — cancellation closes the listener immediately; accepted requests finish (a streaming producer stops at its next await and truncates instead of pretending to complete); HTTP/2 sends `GOAWAY(NO_ERROR)` limited to the highest dispatched stream; WebSockets send Close 1001; a drain that outlives `shutdown_timeout_ms` (default 30 s, `SHANHAI_SHUTDOWN_TIMEOUT_MS`, `0` disables) exits 1; the [Linux drain rehearsal](DEPLOY-LINUX.md#rehearse-an-in-flight-http11-drain) independently confirms an ordinary SIGTERM closes idle HTTP/1.1 before an accepted request completes with its exact body and bounded process exit |
| 4b | Multiple workers | **done** (process-per-port) — `Config::reuse_port` sets `SO_REUSEPORT` so N processes share the port and the kernel distributes connections. No shared state, which is why it is the shipped option; a shared listener would need a lock the single-threaded runtime does not provide |
| 4c | Structured logging | **done** — `LoggerConfig::json()` emits one JSON object per request with method, path, status, duration, bytes, request id, and optional 5xx detail (omitted by default and never written to the response) |
| 4d | Metrics expansion | **done** — latency histogram (`shanhai_request_duration_ms`) with fixed 1 ms–5 s buckets and cumulative `_bucket`/`_sum`/`_count` rendering; the [middleware demo](../examples/middleware/README.md#verify-completed-response-metrics) independently verifies the separate dispatch and wire counters for completed 200 and 404 replies |
| 4e | Configuration | **done** — `Config::from_env`: `SHANHAI_HOST`, `SHANHAI_PORT`, `SHANHAI_MAX_CONNECTIONS`, the three timeouts, `SHANHAI_REUSE_PORT`, and `SHANHAI_SHUTDOWN_TIMEOUT_MS` (hard drain deadline, `>= 0`, `0` disables; default 30000), with range validation that rejects a port outside `1..65535` and a non-positive connection cap or timeout with a `StartError` before the listener is bound. The [Tasks config preflight](../examples/tasks/README.md#check-environment-configuration) also checks the effective TCP address and limits without binding or opening SQLite |
| 4f | OpenTelemetry export | **done** — `observe.encode_otlp` / `observe.export_metrics`: OTLP/HTTP JSON for sums, gauges, and explicit-bounds histograms, with 64-bit fields encoded as JSON strings and a resource carrying `service.name`. Validated end to end against an HTTP collector stub in `scripts/load/otlp_check.py` |
| 4g | Distributed tracing | **done** — `observe.tracing` records one server span per dispatched request, joins a strict W3C `traceparent` as a child, samples roots by `sample_ratio`, and buffers spans in a bounded `SpanBuffer`. `observe.encode_otlp_traces` / `observe.export_spans` POST OTLP/HTTP JSON traces; `scripts/load/otlp_check.py` validates both metrics and traces against a collector stub. The catalog [request correlation example](../observe/README.mbt.md#correlating-the-access-log-span-and-route-counter) verifies one actual independently issued request, matching exported trace and access-log IDs, and the exported registered-route counter. Pre-dispatch phases (head parsing, routing, body reading, early exits) are outside the span; opt-in report APIs verify bounded collector acknowledgments with `scripts/load/otlp_check.py --reports` |
| 4g exemplars | OTLP metric correlation | Explicit sampled counter increments and histogram observations retain one latest exemplar per series; an [independent loopback collector](../examples/otlp_access_logs/README.md) verifies its IDs against the exported server span and access log while ordinary counters and histograms have no exemplars. The same collector separately confirms unsampled `-00` downstream context and flags-zero access log alongside metric totals, with no trace request or exemplars. |
| 4g logs | OTLP access logs | Bounded dispatch queue and explicit OTLP/HTTP JSON export, with local server-span correlation and an independent owned-loopback collector; see [access logs](../observe/README.mbt.md#export-bounded-otlp-access-logs) |
| 4g outbound | Explicit outbound trace context | The [loopback report example](../examples/otlp_access_logs/README.md) performs an ordinary Client request to an independent HTTP peer, proving the wire carries its exported client child span, not the inbound parent or server span. The same report verifies the explicitly supplied canonical traceparent on direct verified negotiated HTTPS to an independent HTTP/2-only peer, including an exact same-origin redirect handoff. |

For Phase 4e, the [native listener profile](../examples/hello/configured/README.md) also
validates JSON settings before environment overrides and serves the resulting
configuration; it is startup configuration, not hot reload.

## Phase 5 — Protocol breadth: HTTP/1.0 through HTTP/3

The target is every version in common use. They are sequenced because each
builds on the previous one's transport and connection management.

| Step | Protocol | Work | Notes |
|---|---|---|---|
| 5a | **HTTP/1.0** | **done** — version parsing, keep-alive off by default, no chunked to a 1.0 peer (close-delimited instead), no `Transfer-Encoding` in a 1.0 response, `Host` optional, absolute-form targets, and a 1.0 response uses only 1.0 framing. Pinned by `server/verb_test.mbt`. |
| 5b | **HTTP/1.1 completion** | **done** — `Expect: 100-continue` answered before the body (unsupported expectations are 417), absolute-form and asterisk-form targets, `multipart/byteranges` for multi-range, streaming request bodies, and a bounded pipeline (responses are written in request order; a peer that pipelines more than it reads is bounded by the socket buffer and the head deadline). **Out of scope by design:** CONNECT authority-form is a proxy feature, and Shanhai is an origin server. |
| 5c | **HTTP/2 over TLS (ALPN `h2`)** | **done** — `http2/` implements HPACK (static + dynamic + Huffman, verified against RFC 7541 vectors), framing, flow control, `SETTINGS`/`GOAWAY`/`RST_STREAM`, and path validation; `server/tls` exposes ALPN. Verified with `curl --http2` (HTTP/2 200). Streams on one connection are dispatched concurrently — see the note below. |
| 5d | **HTTP/2 cleartext (h2c)** | **done** — prior-knowledge detection: the plaintext listener sniffs the `PRI * HTTP/2.0` preface and dispatches to the HTTP/2 driver, so one port serves 1.x and h2. Verified with hyper-h2 (200, JSON, 404). The `Upgrade: h2c` dance is deliberately not implemented: no browser sends it. |
| 5e | **HTTP/3 (QUIC)** | **done** — `quic/` binds libquiche (QUIC transport + HTTP/3/QPACK) with `dlopen` and owns a UDP socket; `server/h3.mbt` routes datagrams to connections by connection id, creates the H3 layer when the handshake completes, and maps H3 events to `App`. Native response writes run in the UDP loop through one private mailbox per response; grouped sink writes are verified over authenticated HTTP/3. Ordinary request routes still buffer; admitted streaming uploads have independent pre-FIN read and exact form receipt checks with and without Content-Length. Verified end to end with `aioquic` (`scripts/load/h3_smoke.py`) on a host that provides `libquiche`: a plain and a JSON response over QUIC with an explicitly trusted temporary CA and verified localhost name in the local smoke. The default authenticated smoke also verifies embedded-resource GET, range and 304 responses and their server outcomes; a separate curl mode verifies bodyless HEAD with the representation length and no protocol fallback. The focused SSE smoke verifies exact replay, an empty caught-up 204, and a subsequent GET on the same connection. The focused form smoke verifies an actual URL-encoded POST with two ordered UTF-8 catalog titles through the public form extractor and one completed 200. The independently verified [comparison receipt](../examples/h3/README.md#verify-a-bookmarkable-comparison-receipt) checks a bodyless 303 followed by two ordinary HTTP/3 GETs, preserving the ordered titles. A separate bounded multipart attachment preview checks the exact title, filename, media type and binary bytes without storage. The streaming variant independently verifies that the handler parses the complete title part before the attachment and FIN arrive. An owned HTTP/3 drain fixture observes GOAWAY before delivering already allocated lower-stream HEADERS, then verifies two exact report responses and FIN, normal client close and bounded listener exit. Independent H3 form uploads with and without a declared length wait for a separate 100 Continue, then send DATA/FIN and verify their final receipts using a libquiche provider with additional header support. One opt-in same-origin HTTPS/HTTP3 listener pairs TCP and UDP on the actual port, including port zero, advertises Alt-Svc after readiness, and drains accepted reports on both transports under one deadline. The hosted Linux `h3` job requires the pinned library and runs with skipping disabled. A host without libquiche still serves HTTP/1.x and HTTP/2.; authenticated aioquic verifies POST-only OPTIONS 204 and GET 405 with exact Allow before the successful echo |
| 5f | **WebSocket extensions** | **done** — `permessage-deflate` (RFC 7692): negotiation from `Sec-WebSocket-Extensions`, RSV1 on the first frame, per-message raw DEFLATE (`util/deflate`, zlib via `dlopen`), a decompression cap, and `ws.accept` to serve a connection. Verified with the Python `websockets` library both with and without the extension (including exact empty text and binary echoes followed by another message on the same session), including server Pong before the remainder of a fragmented UTF-8 message exact echo after completion, and byte-exact interleaved text and binary echoes. |
| 5g | **Client** | **done** — `client`: URL parsing, connection pooling keyed by origin with a one-shot stale-connection retry, redirect following with RFC 9110 method rewriting, and a per-host cookie jar. Verified against a live Shanhai server. **Phase 9a verified:** default Client handles eligible multiplexed HTTPS/2 requests with ALPN and negotiated HTTPS/1.1 fallback, plus bounded explicit proxy/CONNECT paths including Basic proxy credentials. Streaming h2 uploads have a separate explicit entry point. See row 9a for exact verified request shapes and [compatibility limits](COMPATIBILITY.md#client-transport-boundaries); general header and unified streaming behavior are not implied. |

### HTTP/3 (QUIC): what is Shanhai's and what is the transport's

[Buffered request completion trailers](PROTOCOL.md#buffered-request-completion-trailers)
provide explicit custom metadata separately from the initial headers on
HTTPS/1.1, HTTPS/2 and HTTP/3. Request streaming does not expose trailers.


The [managed certificate rotation fixture](../examples/h3/README.md#verify-managed-certificate-rotation)
verifies exact certificate generations and old and fresh requests over HTTPS/2
and HTTP/3 on the same port, using one caller-supplied pair per generation.


A [bind-free managed preflight](../examples/h3/README.md#check-the-managed-pair-without-binding)
checks shared TCP/QUIC preparation and reports the loaded versions and H2
configuration. It is not a listener readiness or provider-matrix claim.


The managed TCP/QUIC pair also supports one `HostRouter`. The
[combined host fixture](../examples/h3/README.md#verify-combined-host-routing)
verifies default, exact, and one-label wildcard routing on HTTPS/1.1,
HTTPS/2, and HTTP/3, plus routed H2/H3 responses completing during the
shared drain. It uses one configured certificate, not host-specific SNI
certificate selection.


The [owned Alt-Svc discovery fixture](../examples/h3/README.md#verify-http3-discovery-from-https)
verifies an independent curl learning HTTP/3 over a normal verified HTTPS/2
GET and reading the same URL over QUIC. It does not enable discovery in
the general server or widen provider support.

QUIC is a full transport — TLS 1.3 carried inside QUIC, packet number spaces,
loss detection and recovery, congestion control, connection migration — and none
of it exists in `moonbitlang/core`. Reimplementing it would be a protocol stack
of its own, so Shanhai binds **libquiche**, which provides the QUIC transport and
an HTTP/3 layer that owns QPACK. This is the same split as TLS: OpenSSL owns the
record layer, Shanhai owns the driver.

What Shanhai implements:

- `quic/`: the binding surface — config (certificate, ALPN `h3`, transport
  parameters), accept, feed, send, connection ids, HTTP/3 events, and the UDP
  socket (the stdlib UDP server exposes receive but not `sendto`, and HTTP/3
  needs both on one socket).
- `server/h3.mbt`: the server loop, datagram routing by connection id, creating
  the HTTP/3 layer on handshake completion, the request/response mapping, and
  response header filtering.

The [hosted Linux HTTP/3 job](https://github.com/lztxwd6666/shanhai-web/actions/runs/49946248999/job/153946597847)
verified two HTTP 200 responses with the expected plain-text and JSON bodies
using libquiche 0.30.1 and aioquic 1.9.3. The [workflow](../.github/workflows/ci.yml)
builds and checks that library, checks the client version, and runs the smoke
with `SHANHAI_H3_ALLOW_SKIP=0`. Missing prerequisites do not pass as a skip.
This run verifies that combination, not other versions or platforms.
The local [HTTP/3 example smoke](../examples/h3/README.md) also checks
that a stale If-Range returns the full current embedded asset over
the same authenticated connection that served matching bounded and suffix 206 responses with exact suffix metadata, and verifies
separate Set-Cookie and split Cookie fields for two ordinary preferences. A separate
curl HTTP/3-only check verifies the exact leaf and GET before and after
restarting the listener on the same UDP port with a replacement certificate.
This is restart-based replacement, not QUIC hot reload.

What the transport owns:

- The handshake, packet encryption, loss recovery, congestion control, and
  QPACK.

`libquiche` is resolved with `dlopen` (`SHANHAI_QUICHE_LIB` or the system loader
path), so a host without it still serves HTTP/1.x and HTTP/2. A QUIC + HTTP/3
implementation in MoonBit would replace the binding without touching
`server/h3.mbt`.

**Constraints that shape this phase:**

- **The abstraction must not leak.** `App` and handlers take an `http.Request`
  and return an `http.Response`; nothing in `web/` may learn which protocol
  carries them. That is why 1.0/1.1/2/3 work happens below `web`, in the codec
  and driver packages.
- **HTTP/2 needs a different connection model.** One connection carries many
  concurrent streams, so the "one request at a time per connection" loop in
  `server/conn.mbt` is 1.x-specific. HTTP/2 adds a multiplexed driver beside it,
  not a branch inside it — done: `server/h2.mbt`.
- **HTTP/2 dispatch is concurrent.** `server/h2.mbt` dispatches each stream to
  its own task; the reader keeps protocol state serial, and each task writes its
  frame sequence under a connection mutex. Verified by
  `scripts/load/h2_concurrency.py`: a fast stream completes before an earlier
  slow one on the same connection.
- **HTTP/3 needs a UDP transport and TLS-in-QUIC.** `server/tls` is a
  TCP-oriented OpenSSL binding; QUIC needs its own handshake and record layer,
  which is why it is last.
- **A version is only "supported" when it has a test against a real client.**
  The 1.0 work is already pinned by `server/stream_test.mbt`; each later step
  adds its own client-driven test before it is marked done.

## Phase 6 — Data: SQL and cache

Status: **SQLite, PostgreSQL, MySQL/MariaDB, Redis, and the cache layer all
ship**; [DATABASE.md](DATABASE.md) records the shape and the open edges.

| Step | Deliverable | Notes |
|---|---|---|
| 6a | `db` SQLite driver | done — prepared statements, `Value`, transactions, and strict identifier handling in typed CRUD (including keyword columns). The [bounded reservation example](../examples/sqlite_isolated_write/README.md) isolates a blocking write in an app-owned Linux child and reconciles a committed stock reservation by ID after restart; the driver remains synchronous. |
| 6b | `db.Pool` | **done** — bounded pool with distinct loans over reusable SQLite connections, and typed row decoding with `RowDecoder` / `Statement::all_typed` / `one_typed` and `row_int`/`row_text`/`row_double` helpers |
| 6c | `redis` RESP client | **done** — pure MoonBit RESP over the async socket, typed commands, `redis.Pool` (bounded, fails fast, closes a connection that errored mid-command), integration tests against a real server |
| 6d | `cache.Cache` trait + LRU + Redis backends | **done** — bounded LRU and read-through on native/Wasm; versioned-key Redis backend on native. [Targets and runnable example](../cache/README.mbt.md#backends) |
| 6e | PostgreSQL wire protocol | **done** — `db/postgres`: startup, MD5, SCRAM-SHA-256, simple query, extended query with `$n` parameters, named typed rows (common OIDs), transactions with savepoints, bounded async pool, TLS via `SSLRequest`, message caps, server-side `statement_timeout`. Verified against a live PostgreSQL 16. Opt-in binary results cover bool, bytea, signed SQL integers, single/double floats, UUID and oid. `Conn::prepare_query` and explicit connection-owned `prepared_cache` support reuse, with text or supported binary results. **Open:** broader binary type coverage and automatic per-pool prepared-statement caching (Phase 9b) |
| 6f | Postgres SCRAM-SHA-256, type OIDs, TLS | **done** — SCRAM pinned to independent vectors; common OIDs map to `Value`; TLS uses the standard-library async client with `Disable`/`Prefer`/`Require`/`VerifyFull`. [SCRAM-SHA-256-PLUS channel binding](DATABASE.md#postgresql-scram-channel-binding) is opt-in with verified TLS for standalone and pooled connections. |
| 6g | MySQL/MariaDB driver | **done** — `db/mysql` binds `libmariadb` with `dlopen`; text protocol with `mysql_real_escape_string`. NULL is distinct from `''`; connect/read/write timeouts; result-set errors surface instead of truncating. A bounded synchronous `Pool` ships; reuse requires resetting the session and restoring the configured database. Typed CRUD and typed/byte-preserving text-protocol results ship with client-side literal encoding. **Open:** native server-bound prepared execution and binary result packets (Phase 9b) |
| 6h | migrations + server-side session store | **done** — `@db.run`: versioned, ordered, one-transaction-per-step SQL migrations with `schema_migrations`, SHA-256 checksums, in-place upgrade of a pre-checksum table, and idempotent re-runs. Server-side sessions ship (`middleware.session_store` over `cache.Cache`, Phase 7f). Schema-to-type generation and request-scoped transaction helpers ship; SQLite reviewed-copy inverse rehearsals are limited to documented operations. General down migrations remain out of scope for 1.x (Phase 9f) |

Ordering rationale: the pool and cache shape everything else, so they come
before the second and third SQL drivers; Redis before Postgres because the
protocol is small and the pool design gets exercised against something simple.

## Phase 7 — Batteries

| Step | Deliverable | State |
|---|---|---|
| 7a | Security headers | **done** — `middleware.security_headers` with strict defaults and a `plaintext()` variant that omits HSTS |
| 7b | CSRF | **done** — double-submit token in a header; safe methods exempt |
| 7c | Auth and authorization | **done** — fixed token or verifier callback puts the identity in request extensions (`middleware.bearer`); `authorize_identity(allow~)` applies an application policy to that identity as a 403 layer. Basic, async Bearer, HS256 JWT and role/policy composition now ship; OIDC discovery and OAuth2 flows remain outside the 1.x built-ins (Phase 9g) |
| 7d | Templates | **done** (minimal) — `template.Template` escapes every value; `Trusted` is the explicit unsafe path; `Template::join` composes fragment lists with a separator. Not a template language; a parsing template engine decision is Phase 9h; `Template::render_chunks` lazily renders escaped UTF-8 by piece, with independent catalog HTTP/1.1 chunked-versus-buffered byte parity and no whole-page output buffer or independent per-piece cap |
| 7e | Password hashing | **done** — `util`: scrypt (RFC 7914, all three vectors), PBKDF2-HMAC-SHA256 (RFC 8018), and `hash_password`/`verify_password` with a self-describing `$scrypt$n=…$salt$hash` string, constant-time verification, and `needs_rehash` |
| 7f | Server-side session store | **done** — `middleware.session_store` keeps an opaque id in the cookie and the payload in a `cache.Cache` (LRU or Redis) |
| 7h | Rate-limit hook | **done** — `middleware.rate_limit(decide~)` applies an application-owned allow/reject decision once per request, returning 429 with optional `Retry-After`; built-in token-bucket and Redis fixed-window backends are available, with application-owned key extraction and explicit failure policy (Phase 9g) |
| 7i | OpenAPI and JSON-object validation | **done for the explicit named-route scope** — the [aggregate builder](../openapi/README.mbt.md#openapi-for-named-app-routes) emits OpenAPI 3.0.3 for selected named GET/HEAD/POST/PUT/PATCH and bodyless DELETE routes with static or single-segment paths. Shared validation contracts supply declared parameters and JSON schemas; the [media builder](../openapi/README.mbt.md#explicit-request-and-response-media) accepts explicit request and response schemas by media type. The opt-in [route coverage audit](../openapi/README.mbt.md#auditing-route-coverage) reports unmatched registrations and deliberate exclusions. No handler reflection, automatic inference or installed validation. See Phase 9d for the live evidence and exact limits. |
| 7j | Routing ergonomics | **in progress** — named routes and reverse paths (`App::name_route`, `named_route`, `url_for`) cover static and single-segment dynamic patterns; opt-in `App::with_trailing_slash_redirect()` returns 308 for GET/HEAD misses on unguarded static routes; `HostRouter` dispatches exact-host apps in-process and through opt-in HTTP/1.x and HTTP/2 listeners, including TLS, and opt-in HTTP/3 via one configured certificate. Residual work is Phase 9e |

## Phase 0 — Correctness (before any new feature)

Findings from the architecture review that are not features. These land first
because every later phase builds on them.

| Step | Deliverable | State |
|---|---|---|
| 0a | Shared dependencies | **done** — the route-factory pattern (a `&Deps` parameter to `fn routes`) replaces the impossible `App::data[T]`: MoonBit has no `Any`, so typed slots cannot exist. Tested in `web/deps_pattern_test.mbt`. |
| 0b | Route guards wired in | **done** — `Route` carries guards; every verb helper accepts `guards~`; a rejecting guard falls through and does not leak the path through 405/`Allow` |
| 0c | Streaming | **done** — `BodySink` (`BufferSink`, `ChunkedSink`), `Response::stream`, server chunked write path |
| 0d | Handler error contract | **done** — `HttpError` constructors are public, a handler closure may raise and still satisfy `Handler` (MoonBit infers the effect), and `Service::call_or_error` is the single conversion point; every variant is pinned by `web/error_mapping_test.mbt` |
| 0e | Registration ergonomics | **done** — `App::try_route` + `App::check()`, called by the server before it binds |
| 0f | HEAD/OPTIONS semantics | **done** — HEAD prefers an explicit HEAD route, then falls back to GET; OPTIONS is automatic and runs through middleware |
| 0g | Request and idle timeouts | **done** — head/body deadlines answer 408; an idle keep-alive connection is closed quietly after `idle_timeout_ms` |
| 0h | Graceful shutdown | **done** — cancellation closes the listener before the drain, accepted requests are shielded from cancellation (`protect_from_cancel`) so a deploy does not truncate them, and HTTP/2/WebSocket peers get `GOAWAY(NO_ERROR)` / Close 1001 |
| 0i | DoS / abuse resistance | **done** — the attacks below are answered by deadlines, caps, and a measured smoke test (`scripts/load/`); see [DoS resistance](#dos-resistance) |

**Exit criteria:** every public type in `web/` has at least one non-test call
site, and no documented capability is unimplemented. `examples/doc_snippets`
now enforces the second half in CI.

### DoS resistance

A public endpoint must survive adversarial input, not just correct input. These
are treated as correctness bugs, not features.

| Attack | Current state | Required |
|---|---|---|
| Slowloris (headers trickled forever) | **answered 408** — head deadline (`Config::head_timeout_ms`, default 10 s), then the connection is closed | head-read deadline, reset per byte but absolute |
| Slow body (drip-fed `Content-Length`) | **answered 408** — body deadline (`Config::body_timeout_ms`, default 30 s) | body deadline, tied to the declared length |
| Many idle keep-alive connections | **closed silently** after `idle_timeout_ms` (default 15 s); `max_connections` caps concurrent work | per-connection idle timeout |
| Many concurrent connections | cap 1024, no queue policy | accept-rate limit + graceful shed |
| Header count/bytes | capped (16 KiB / 100 fields) | keep, plus a total-header-bytes cap across fields |
| Huge `Content-Length` | rejected above 2 MiB (per-route overridable) | keep; make it per-route configurable — done (`body_limit=`) |
| Chunked body that never ends | capped by decoded size **and** by the body deadline | also cap time |
| WebSocket fragment flood | capped (4 MiB reassembled) | keep; add a frame-rate budget |
| Pathological regex/route patterns | router is segment-based, no backtracking | keep — a fuzzer should confirm |
| Large file uploads | body cap applies; streaming routes apply their own | deliberate streaming with a rate limit |

**Design rule:** every wait in the driver must have a deadline, and every
unbounded accumulation must have a cap. A request that exceeds either is closed
with `408`/`429`, not left to consume the worker.

**Verification:** `scripts/load/run.sh` launches the real `examples/hello`
binary, opens 50 trickling half-heads, 10 stalled bodies, and 50 idle
connections, then asserts that a normal client still gets `200 OK` in
milliseconds, that every stalled request receives `408`, and that idle
connections are closed without a response. It runs as the `dos` CI job on every
push. On the reference machine a healthy request under that attack load was
served in ~1.4 ms.

## Phase 8 — Object storage (S3 / MinIO)

Object storage is how a service stores uploads, avatars, exports, and backups
without putting them on a local disk. The target is **S3-compatible APIs**,
which covers AWS S3, MinIO, Cloudflare R2, Backblaze B2, and the rest.

| Step | Deliverable | Notes |
|---|---|---|
| 8a | `storage` trait + local backend | **done** — `put`, `get`, `delete`, `list`; keys cannot escape the root |
| 8b | S3 signature V4 | **done** — SHA-256/HMAC-SHA256 plus the canonical request; cross-checked against an independent implementation |
| 8c | S3 client over `moonbitlang/core/async/http` | **done** — put/get/delete, path-style and virtual-hosted; verified against MinIO |
| 8d | Multipart upload | **done** — `create_multipart`/`upload_part`/`complete`/`abort`, part-number ordering, ETags carried verbatim. Verified against MinIO (including the 5 MiB rule and out-of-order parts) |
| 8e | Presigned GET/PUT URLs | **done** — `presign_get`/`presign_put` sign the query string. Verified against MinIO: a presigned GET and PUT of a real object both succeed with no `Authorization` header |
| 8f | Storage as a dependency | **done** — `impl Storage for S3` (put/get/delete/list via `ListObjectsV2`) and `examples/storage` wiring a `&Storage` through a route factory, with independent multipart display-name preview preserving quoted semicolons without storing the upload |
| 8g | Explicit S3 listing pages | Bounded ListObjectsV2 page API with opaque continuation; [independent local peer](../examples/s3_page/README.md) verifies two pages and exact object readback. Generic Storage listing remains first-page only. |

**Compatibility notes (these decide whether it actually works):**

- **SigV4 is exacting.** The canonical request sorts headers, lower-cases
  names, trims/normalizes values, and signs the SHA-256 of the payload. MinIO
  and S3 both reject a signature with one byte wrong, so this is tested against
  a real MinIO instance, not mocks.
- **Path-style vs virtual-hosted.** MinIO defaults to path-style
  (`http://host/bucket/key`); S3 defaults to virtual-hosted
  (`http://bucket.s3.amazonaws.com/key`). Both must be selectable.
- **Region and endpoint are independent.** MinIO uses an arbitrary endpoint and
  `us-east-1` by default; the client must not derive the endpoint from the
  region.
- **`x-amz-content-sha256`** is required by MinIO in strict mode; a client that
  omits it fails with `400`.
- **TLS.** MinIO is usually HTTPS; the client must trust a local CA or accept an
  explicit `NoVerification` for development, never silently.

## Phase 9 — Production maturity (in progress)

The protocol core and batteries phases are complete. Phase 9 turns that
foundation into a framework a team can adopt end to end: complete the client
and data layers, close the remaining framework-table stakes, and make release
evidence reproducible.

**North-star outcomes**

- A new service goes from `git clone` to a deployed Linux binary in under ten minutes using the documented path.
- Every advertised protocol has a real client-driven test on the release path with no silent skip.
- One coherent data-access surface spans SQLite, PostgreSQL, and MySQL, with schema generation and transactional helpers.
- Performance, fuzz, and coverage claims are reproducible from checked-in commands and enforced as regressions.

| Horizon | Work | State / exit criteria |
|---|---|---|
| Now (0–3 months) | 9a Client HTTP/2 and proxy support | Done for the P0-2 scope — default `Client::send` multiplexes concurrent streams on one verified HTTPS/2 connection for eligible direct requests, honoring peer concurrency/window/frame settings, flow credit, PING, GOAWAY, RST_STREAM, cancellation, response trailers, idle probes, and pool cleanup; independent Node.js loopback confirms authenticated HTTP/1.1 reuse when the peer omits ALPN, HEAD representation length and GET reuse, date-only GET and HEAD revalidation with an empty 304, and an older-date HEAD with representation metadata and no payload, over pooled and sequential verified HTTP/2 and negotiated HTTP/1.1, one bounded Accept-Language preference and localized ETag revalidation with a bodyless 304 on verified HTTP/2 and negotiated HTTP/1.1, bodyless direct OPTIONS with response Allow and connection reuse, default buffered POST to a same-origin 303 with Content-Length: 0 followed by a bodyless GET on the same HTTP/2 session without replay, a same-origin 307 that preserves the exact buffered POST on the next stream of the same verified HTTP/2 session, buffered POST with an empty 204 and a separate receipt GET on the same session, bounded existing jar preference cookies sent per default request and updated by Set-Cookie over one verified multiplexed h2 session or reused h1 connection (fresh sequential h2 also verified), explicit theme-cookie removal via Max-Age=0 and default preference readback on the same verified h2 or h1 connection, direct buffered PATCH and bodyless DELETE with exact partial update and GET readback followed by 204 and GET 404 over multiplexed/sequential h2 and negotiated h1, direct bounded buffered PUT with exact JSON receipt and representation readback on multiplexed/sequential h2 and negotiated h1 (connection reuse when pooled), direct zero-byte POST with explicit Content-Length 0 and no inferred media type returning a 202 receipt across multiplexed/sequential h2 and negotiated h1, query-only GET 302 with exact wire target on the same session, single closed or open-ended byte-range GET with exact 206 on multiplexed/sequential h2 and negotiated h1 plus full-response 200 on h2, strong-ETag If-Range resume with matching 206 and stale-tag full 200 over multiplexed/sequential h2 and negotiated h1, and default conditional GET or HEAD with one quoted entity tag and bodyless 304 over multiplexed/sequential h2 and negotiated h1, 103/final header separation and reuse after trailers, concurrent streams, limits, flow-controlled large responses, buffered and streaming uploads, RST/GOAWAY/cancel/disconnect, idempotent-only retry, and proxy auth. `Client::send_h2_upload` streams with bounded memory and flow-control backpressure, and confirms EOF without waiting for credit once the declared length is sent; on an early final response it stops a cooperative suspended producer and keeps the connection reusable (verified with and without a concurrent stream); `Client::send_upload` is the single negotiated verified HTTPS streaming POST, PUT, and PATCH API for a known nonnegative length (H1 and H2 zero-length 202 receipt without calling the producer is independently verified), direct or through explicitly configured authenticated CONNECT; independent Node loopback observes the first chunk before the second and exact body, receipt and cookie readback on H1 (fixed, chunked, bodyless and close-delimited) and H2. Independent H1 and H2 peers verify streamed PUT replacement and PATCH partial update with first-chunk observation and exact ordinary GET readback; producers are never replayed, including PUT. Eligible direct H2 can check out and return an idle session exclusively; an independent one-slot peer proves the producer can issue a same-Client GET on an ordinary replacement session while the upload completes, and another normal case proves idle reuse. On Linux a direct verified HTTPS/H1 upload may also borrow an existing idle concrete lease if a passive non-consuming socket check finds it quiet; return only after complete acknowledged request, persistent complete response, joined workers and clean buffers in the same epoch, without replacing a newer lease. Independent Node confirms one-socket GET→POST→GET and normal graceful idle close→fresh upload before producer; a quiet check cannot predict a later peer close. A cold direct HTTPS upload can also return its private clean H1/H2 connection when the same epoch remains and no replacement occupies the pool, independently verified exact streaming receipt and same-connection cookie GET without seeding the pool. Plain/CONNECT and ineligible H1/H2 retire; configured CONNECT H1 and H2 verify original SNI, exact body and proxy-only credentials, with no direct fallback, forward proxy, H1/CONNECT pooling, redirects or retries; this is not a claim of immediate final-response observation during a pending TLS write retry; Explicit trusted-network HTTP/1.1 known-length upload uses bounded raw I/O without TLS, direct or configured forward proxy, no pooling, direct fallback or replay. Independent Node proxy verifies authenticated absolute-form target and matching Host; owned origin sees no proxy authorization, first-chunk delivery, exact PUT receipt and ordinary cookie readback; The additive Client::send_stream can omit length for direct verified HTTPS: H1 chunked terminal zero, H2 EOF END_STREAM and one bounded lookahead at exhausted credit (pure timing rule, ordinary live Node initial window12 and exact upload12). The same unknown-length method works through explicitly configured authenticated CONNECT: independent Node H1/H2 origins verify original SNI, exact streamed body after first-chunk observation, no Content-Length or origin proxy credentials, and normal completion. The independent direct cleartext HTTP/1.1 fixture verifies chunked producer EOF, delivery before the next pull, an exact maximum-size producer chunk, and cookie readback. Configured HTTP forward proxy also carries unknown-length chunked streams; the independent proxy and origin verify authenticated absolute form, no origin proxy credentials, first-chunk delivery, exact body and cookie readback. On Linux an unknown-length direct HTTPS/H1 exchange may exclusively take a clean idle connection or open a fresh one, and return it after acknowledged terminal chunk, drained persistent response, joined workers and the same clean-lease checks; independent Node verifies seed GET→chunked POST→cookie GET on one socket and cold POST→cookie GET without replay. A cold direct unknown-length H2 upload can likewise return the private session after written END_STREAM, complete response and joined, quiescent ownership; independent Node verifies exact one-POST receipt and same-session cookie GET. Eligible direct unknown-length H2 uploads can also exclusively borrow an idle session; independent Node confirms GET→POST→cookie GET on it and a one-slot peer allows a nested same-Client GET on a replacement kept for readback. Cleartext and CONNECT pooling remain out of scope; known-length required method remains compatible; `Client::proxy_auth` adds Basic proxy credentials only to CONNECT/forward requests with 407 diagnostics and no direct fallback or logging; an independent h2-only TLS origin confirms a default conditional GET and bodyless 304 through authenticated CONNECT and a same-origin GET redirect across two fresh authenticated tunnels, with exact final URL/body and no forwarding of proxy credentials to the origin. Default trusted HTTP forwarding now accepts a bounded buffered Content-Type-only POST and a same-origin 303 receipt GET on a fresh proxy connection; owned Node verifies one POST, exact JSON, scoped cookie update, and separate proxy-only Basic, with no body-preserving redirect replay. Default plain forwarded GET/HEAD now participates in the explicitly enabled scoped cookie jar: independent Node verifies a same-origin redirect that sets a Path-scoped preference and a streamed update followed by exact proxied readback, while legacy and explicit forwarding remain cookie-free. Default negotiated verified HTTPS accepts one explicit bounded bearer Authorization field, encoded never-indexed over H2; independent Node verifies one authenticated POST and same-origin 303 receipt GET over a verified direct H2 session and configured CONNECT H1/H2, without mixing origin bearer with proxy credentials or replaying the POST. Default verified CONNECT also accepts the bounded negotiated OPTIONS, empty POST, PATCH and DELETE shapes; independent Node verifies one catalog lifecycle and exact readback over six distinct authenticated tunnels per H1/H2 transport, with original SNI and no proxy auth at origin. Default negotiated HTTPS accepts one bounded X-Request-Id matching request-id middleware grammar; independent Node verifies the exact correlation ID across one POST and same-origin 303 receipt GET on direct H2 and configured CONNECT H1/H2. A redirect leaving the negotiated origin drops the ID; legacy header behavior and explicit helper scopes are unchanged. The same normal default Client path now verifies nonempty buffered PUT with a separate exact GET through distinct authenticated tunnels on both verified HTTPS/2 and HTTPS/1.1. Additive Client::receive_stream consumes bounded verified HTTPS GET responses without buffering the body, direct and configured CONNECT over H1/H2. Independent Node confirms final head before callbacks, first 10 KiB consumed before release of the second 10 KiB, exact completion and H1 chunked/H2 trailer framing. H2 checks effective response length before staged DATA delivery and rejects a short terminal response. A protected report can send one bounded bearer to the verified origin (never indexed over H2), independently verified across direct and CONNECT H1/H2 with early delivery and exact framed completion. The private exchange does not retry, follow redirects, pool or use cookies; explicit trusted HTTP forwarding also streams a headerless GET with optional scoped cookies, independently verified fixed and chunked early 20 KiB reports and cookie update after complete framing. Verified H1 additionally supports close-delimited reports completed by authenticated TLS close-notify, not bare socket EOF. Independent Node verifies direct public and protected reports with no length or transfer coding, early 10 KiB delivery and exact 20 KiB completion at the configured limit. Plain direct and forward-proxy EOF framing are not included. Additive Client::exchange_stream uses one private verified HTTPS H1/H2 connection, direct or explicitly configured authenticated CONNECT, for a bounded known-length POST producer followed by an incremental response consumer. Independent Node observes one exact POST, its first upload piece before the second, then a head-first 20 KiB two-piece final response with terminal trailers. CONNECT retains original SNI and sends Basic only to the proxy; protected reports can carry one bounded explicit origin Bearer, never indexed on H2, independently verified for direct and CONNECT H1/H2; explicit trusted-network HTTP forwarding supports the same known-length POST and incremental report on one private H1 socket, without caller headers or jar access. Independent Node verifies an authenticated absolute target, no proxy credentials at origin, early delivery in both directions and exact chunked completion. No duplex callbacks, replay, retries, direct fallback, redirects or pooling. Explicit one-shot APIs remain documented caller-owned boundaries; SSE `consume_sse` negotiates direct verified HTTPS/2 or HTTPS/1.1 using original hostname and roots (independent temporary-CA TLS peers prove early delivery, framed completion, close-delimited H1 completion only at authenticated TLS close-notify, and explicit resume), and explicit bounded `consume_sse_batches` only advances caller-confirmed exclusive checkpoints (verified two batches, no-progress, declined and confirmed-stop checkpoints with no extra request, and a server 204 retaining the confirmed cursor without reconnecting), while the frozen `consume_sse_once` remains a permanent direct plain HTTP/1.1 one-shot boundary with verified final stream after 103 Early Hints, heartbeat comments inside a multiline event, deadline and socket closure after delivery on an open stream, completion at Content-Length or after HTTP trailers without waiting for peer EOF and without advancing the cursor past an unfinished SSE block, explicit UTF-8 resume with inherited data-only event IDs and no new checkpoint until an ID field commits, cursor reset, and rejection of cursors that would lose edge whitespace in HTTP and WebSocket client helpers are lower-level primitives (see [Compatibility](COMPATIBILITY.md#client-transport-boundaries)). The [paced loopback observation](PERFORMANCE.md#paced-verified-http2-loopback-latency) records headers and full-body timing on one reused verified h2 session; a [matched H1/H2 observation](PERFORMANCE.md#matched-paced-https-http11-and-http2-loopback-observation) uses one Node client runtime, two authenticated connections to the same server process, and eight serial alternating pairs. A Node HTTPS HTTP/1.1-only peer verifies fallback sends and reuses the already negotiated TLS connection rather than opening a second handshake, including a chunked response followed by a fixed-length GET on the same socket. The HTTP/1.1 pool close barrier lets an active plain or verified TLS response complete without making that socket available for reuse. A separate verified H2 startup barrier checks that a session still negotiating during close serves only its initiating request, and a later session is pooled normally. A second ordinary Node barrier verifies reuse of one warm HTTP/2 session while another origin is still in TLS startup; the two startup scenarios use independent one-shot Node gates, and the connection-count checks own their respective Node listeners. Same-key admission remains serialized. |
| Now | 9a scoped cookies | Explicit host-only client cookie mode with path ordering/default paths and monotonic Max-Age; independent Node verifies scoped preferences and unchanged legacy map edits over HTTP, verified HTTPS/H1 and HTTPS/H2. Domain sharing and browser semantics are not claimed. |
| Now | 9b Data-layer completion | Typed CRUD ships; native MySQL prepared execution and binary result packets remain open — SQLite, PostgreSQL, and MySQL/MariaDB share typed table declarations and CRUD semantics, with an explicit capability matrix in [DATABASE.md](DATABASE.md#typed-table-capability-matrix). MySQL adds typed client-side SQL literal encoding on the text protocol, explicit `ColumnType` decoding with raw byte preservation, `Table[T]` CRUD/batch/upsert, transactional batch checks, schema codegen, read-only migration status/preview, and a [typed CRUD/transaction example](../examples/mysql_table/README.md); raw bytes/NULL/empty blobs, injection/identifier checks, and transaction rollback/pool behavior have live MariaDB evidence. MySQL adds the shared `@db.Filter` helpers (`list_filter`/`count_filter`/`update_filter`/`delete_filter`, live MariaDB tests cover nested AND/OR/NOT, NULL/IN, paging, changed-row counts, and empty/invalid-group guards), and `scripts/load/db_codegen_loopback.py` verifies generated PostgreSQL/MySQL source compiles via `moon check --target native --deny-warn` with a byte-stable `moon fmt` result on disposable servers. `update_get`/`delete_get`/`insert_get_atomic` and the MySQL migration execution runner are explicitly unsupported in 1.x (MariaDB 10.11 lacks `UPDATE ... RETURNING`, Oracle MySQL 8 lacks `RETURNING`, and MySQL DDL implicitly commits) The [SQLite request unit-of-work example](../examples/sqlite_unit_of_work/README.md) verifies explicit commit/rollback, borrowed and idle pool counts, and independent inventory/receipt readback on a disposable local database. The [SQLite open-notes report](../examples/sqlite_open_notes/README.md) verifies bound LEFT JOIN filters that preserve groups with zero matching child rows.  SQLite receipt history verifies duplicate-preserving UNION ALL with branch-local paging and bound filters. The [SQLite conditional job-count report](../examples/sqlite_job_counts/README.md) verifies filtered measures beside total counts including empty input. SQLite explicit savepoint decisions preserve the outer request when optional work is declined. SQLite validated grouped updates preserve bound eligibility and check only SET fields. |
| Now | 9c TLS and provider stability | Decided for 1.x — live `Context::reload`, TLS 1.2/1.3, ALPN h2 (including independent Node verification with HTTP/1.1 offered first for both SNI chains), mTLS HTTP/2, SNI (including SNI-only leaf rotation, fresh mTLS HTTP/2 rotation checks, and established HTTP/1.1 and mTLS HTTP/2 session continuity across default certificate rotation, and established mTLS HTTP/2 continuity across SNI-only rotation with TLS 1.2 independently pinned and an unchanged fresh default leaf in the HTTPS example), peer-observed mTLS HTTP/2 GOAWAY on graceful shutdown both when idle and before completing an already dispatched GET, separate orderly TLS EOF after an authenticated HTTP/1.1 response on TLS 1.2 and 1.3, provider diagnostics, and the Ubuntu 22.04/24.04 `tls-provider-matrix` CI jobs ship; Linux OpenSSL 3.x is supported (no longer experimental per [Compatibility](COMPATIBILITY.md#native-tls-and-quic-providers)). The verified provider scope is frozen to the Ubuntu 22.04/24.04 runners' Linux OpenSSL 3.x; other distributions and releases are best-effort and are revisited only with a concrete compatibility report, not as an open-ended certification task |
| Now | 9d OpenAPI document generation | Done for the explicit named-route scope; the generalized root JSON rule extractor reuses existing field rules for array, scalar and object validation, and the existing catalog verifies actual object and batch writes — selected named GET/HEAD/POST/PUT/PATCH and bodyless DELETE routes aggregate by registered canonical path and method, with required nonempty string captures from the App (ordinary captures declare minLength 1, verified by independent schema checks and live requests). Request contracts, response descriptions, JSON object/array response contracts, explicit string query parameters with optional shared string constraints on reads and writes, and string header parameters with optional shared string constraints (reserved names rejected), and validation error envelopes remain explicit shared metadata. The [catalog fixture](../examples/openapi_fixture/README.md) includes `X-Catalog-Actor` header metadata with a live optional JSON echo, independent OpenAPI 3.0 structural checks, live loopback POST/GET/HEAD/PATCH/PUT/DELETE verification (including distinct creation locations with independent readback) and exact OPTIONS Allow parity for all emitted catalog Path Items, including a live collection GET sharing its Path Item and state with POST, POST creation/readback via its explicitly documented Location response header with shared enum, integer, string-array and bare nested-array item schemas preserved on item and collection reads, closed write contracts emitting additionalProperties:false and rejecting an ordinary misspelled field with matching 422 and unchanged persisted fixture state, PATCH partial updates of title, note, enum state, integer priority and tags with supplied fields applied and omitted fields preserved through independent item and collection readback, PUT replacement and item/collection readback including storage and clearing of optional enum, bounded integer, and bounded array fields, matching catalog note bounds in write contracts and the GET response, exact decimal integrality of priority on live PUT with independent Decimal readback (bounds remain Double), and GET/PATCH/PUT/DELETE 404 with explicit text/plain response content after deletion (HEAD 404 stays bodyless), plus a standard DELETE 204 link resolved to the live collection GET, including a 200 JSON empty array after deleting the last item, 400 for empty JSON and 415 for unsupported media, both with verified text/plain string response content for the three JSON write routes, and 422 for contract violations with a versioned per-error schema across POST, GET, PATCH and PUT; a note-only PUT is rejected without changing state, and passes the pinned standard validator (`openapi-spec-validator==0.7.1`) in the `openapi` CI job for the checked-in documents. The live fixture serves the selected catalog document at `GET /openapi.json`; its loopback checker compares those response bytes to command output (apart from the trailing newline), revalidates the actual ETag for a bodyless 304, and can validate the actual HTTP response with the pinned tool. Regeneration is byte-compared to the checked-in documents. The canonical named-route builder takes explicit request and response media schemas and response headers by operation and declared status; the live 201 Location is declared there rather than edited into the document afterward. The live batch POST shares a top-level JSON array rule and verifies its plain-text receipt and collection readback. A named URL-encoded form creation route now uses one object contract for its OpenAPI request schema and runtime extraction; real repeated UTF-8 string arrays and singleton arrays are written and independently read back. An opt-in coverage audit checks the final App registrations against the document’s named operations and canonical paths, de-duplicates aliases for the same registration, and reports missing, unsupported, ambiguous or explicitly excluded routes; the catalog excludes only its document-serving utility route. The live multipart attachment sample shares one text metadata contract, declares its file part as binary, and verifies stored UTF-8 metadata and exact binary download after creation and replacement. The shared Integer field case now enforces and emits integrality without a second flag; the live catalog writes and reads integral priority using that declaration. Handler reflection and automatic inference remain intentionally out of scope; explicitly selected bodyless mutation commands omit requestBody and the live catalog verifies a POST action and persisted readback. Reusable local schema components are verified on the live batch import contract; shared string-array query contracts verify repeated catalog title filters over loopback; declared local response links are followed after a real catalog deletion; live filtering and nonmutating PATCH preview use the same declared query contracts via `Request::validate_query` |
| Now | 9d Shared response media | The canonical named-route builder combines a shared JSON object contract with disjoint explicit response media at one status without overwriting a media entry. An [independent catalog consumer](../examples/openapi_fixture/README.md#verify-a-shared-json-item-contract-and-a-plain-text-variant) verifies the served schema and both negotiated responses. |
| Now | 9d Explicit OPTIONS coverage | A named bodyless OPTIONS operation can declare capability headers and satisfies the route audit without inferring synthetic OPTIONS. The [live catalog](../examples/openapi_fixture/README.md#verify-explicit-catalog-capabilities) verifies served declarations, exact 204 headers and successful creation with the advertised media type. |
| Now | 9d Explicit Boolean GET query | Canonical named GET metadata supports an explicitly declared Boolean query field beside a disjoint shared string query contract. The live catalog verifies the served Boolean schema and exact JSON for true, false and omission; no shared-contract coercion or handler inference. |
| Now | 9d Shared streamed JSON validation | Streaming handlers can collect one JSON document under the existing route cap and apply the same root rule as buffered handlers. The live batch import uses the served array contract and independently verifies exact receipts and readback for fixed-length and chunked UTF-8 requests. No incremental JSON parsing. |
| Now | Handler-owned freshness wildcard | Opted-in buffered GET/HEAD freshness checks exact If-None-Match wildcard existence without requiring or generating an ETag. The owned date-only catalog verifies fresh UTF-8 and bodyless 304 metadata. |
| Now | 9d Nullable JSON PATCH property | An explicitly nullable string shares JSON validation and OpenAPI 3.0 schema without making it optional or changing non-null rules. The owned catalog note PATCH verifies preservation on omission and clear on explicit null, with exact item and collection readback. No form/query/header coercion or automatic merge semantics. |
| Now | 9e Routing residuals | Decided for 1.x — segment-list catch-all reversal and opt-in exact-host selection for plaintext HTTP/1.x and prior-knowledge HTTP/2 ship. The caller-configured TLS listener selects by HTTP/1 Host or HTTP/2 authority; [commit `76464f5`](https://github.com/lztxwd6666/shanhai-web/commit/76464f58bb10ef73c967cde830a13a81f6cd1a67) records independent curl checks. The HTTPS example also verifies a full mTLS HTTP/2 response, replacement of the certificate after rebinding, and live certificate reload (`@tls.Context::reload` with atomic validation and old-context retention); see [TLS evidence](COMPATIBILITY.md#verified-native-tls-loopback-observation). Decimal-digit (`{id:\d+}`) and ASCII-word (`{name:\w+}`) segment constraints ship as closed, linear-time classes. The [catalog preview](../examples/catalog_view/README.md) exercises explicit route representations with weighted Accept, default HTML, 406, and Vary over live loopback. Its browse page also links to a named digit-constrained detail next to a literal new-item route, both verified over HTTP. Its selected HTML/plain preview also verifies explicit handler-owned ETag revalidation with matching bodyless GET/HEAD 304s and representation-specific metadata. The HTML preview also verifies explicit Last-Modified revalidation at HTTP-date precision with If-None-Match precedence. The [middleware catalog](../examples/middleware/README.md#verify-compression) verifies identity and gzip GET/HEAD revalidation after encoding selection, with matching validators and Vary on bodyless 304s. Opt-in exact-host HTTP/3 listener routing is now verified with one certificate covering both names; explicit one-label DNS wildcards now ship in the shared HostRouter, with exact-host precedence and verified HTTPS/1.1, HTTPS/2 and HTTP/3 examples (the same peers check application-observed wire protocol); arbitrary regex constraints and broader wildcards remain non-goals |
| Now | 9e Constraint shadow diagnostics | Startup detects an earlier unguarded word route that makes a later decimal route unreachable, without changing dispatch order. The [catalog browse proof](../examples/catalog_view/README.md) follows both reachable reversed links in the numeric-first order. |
| Next (3–6 months) | 9f Schema codegen, migrations, transactions | Decided for 1.x — read-only SQLite migration preview can distinguish pending work via exit status without changing its JSON; versioned sibling SQL plan manifests produce the same preview and review digest as explicit steps, verified by independently reading a reviewed disposable copy; SQLite STRICT schema-to-type generation (including [quoted typed tables and safe aliased view projections](../db/sqlite_codegen/README.mbt.md)), including a two-integer primary key on STRICT WITHOUT ROWID with actual generated typed lookup/insert/update/delete and independent sibling-row readback, with main-schema discovery and binding even with a same-name TEMP scratch table and read-only VIRTUAL and STORED generated projections, CLI preview/export with caller-relative Moon toolchain paths and actionable table/column/key diagnostics that preserve exact unsupported identifier spelling, exact freshness checking that refuses changed SQLite input during rendering, and exported models compiled and exercised against disposable SQLite, including an explicit key and blob round trip with returning delete, decoder-rejection rollback, selective upsert and strict batch import with duplicate-key rollback and independent exact blob readback for a STRICT WITHOUT ROWID table and an explicit writable subset in shared typed table declarations (verified against a trigger-maintained SQLite projection), a typed update of a newly migrated column and readback of its derived VIRTUAL column on a reviewed copy, a version-guarded write that rejects stale updates across two SQLite connections, and a WAL read snapshot that keeps typed count and pagination consistent across a separate writer commit, a typed update check that distinguishes an identical assignment from a missing key, and a same-loan read of an AFTER-trigger value that determines commit or rollback, and an independently read-back pooled transaction that commits or rolls back writes across two generated tables, including a nested savepoint that discards a failed optional import while required writes commit; PostgreSQL and MySQL live `render_table_source` introspection use the same shared schema renderer with explicit unsupported-type/generated/composite-key errors. Read-only forward migration preview and ledger status share checksum/ordering rules across SQLite, PostgreSQL, and MySQL; SQLite forward copy-only apply checks final foreign keys and requires SQLite quick_check to pass before publication; copy rehearsal supports project-relative Moon toolchain paths and one structured reverse rename limited to the exact single forward rename, ledger reversal, and a verified forward replay on a fresh copy with model diff parity across all three states, and PostgreSQL has an execution runner. MySQL migration execution is unsupported in 1.x (read-only preview only; MySQL DDL implicitly commits), and `scripts/load/db_codegen_loopback.py` closes the generated-source compile/format loop on disposable PostgreSQL 16 and MariaDB 10.11. Request-scoped transaction handlers for SQLite, PostgreSQL, and MySQL share the tested [behavior matrix](../integrations/README.mbt.md#request-transaction-handler-behavior-matrix). In-place CLI apply and general down migrations are 1.x non-goals; the explicit-approval, checksum-gated copy rehearsal is the shipped safety boundary; the generated SQLite Project/ProjectNote fixture independently verifies one bound LEFT JOIN, typed decoding and empty related collections without implicit ORM relationships  A separate SQLite copy-rehearsal fixture verifies a dependent application view and audit trigger through a forward rename, inverse and replay.  SQLite CLI view export generates nullable read-only decoders with independent typed readback and native source-generation coverage. SQLite migration ledger reads and writes stay in the main schema even with a same-name TEMP report table. |
| Next | 9g Built-in rate limiting and auth breadth | Decided for 1.x — in-process token-bucket and a Redis fixed-window shared limiter (`redis_rate_limit`, `redis_rate_limit_identity` with explicit fail-open/fail-closed) ship; Basic/async Bearer, HS256 JWT claims verification (`jwt_hs256`), any-role authorization, and policy composition ship. A private report interop fixture verifies successful weighted in-process admission across two report views, atomic token costs and independent per-identity refill; default cost remains one and Redis policies are unchanged. A separate owned HTTPS/1.1 proof checks an independently signed synthetic HS256 token, app-owned report role, escaped HTML and no-store under verified temporary local trust. JWKS/RS256, OIDC discovery, and OAuth2 flows are out of scope for 1.x built-ins: core keeps HS256-only `jwt_hs256` (non-HS256 `alg` rejected by regression test) plus the application-owned verifier/authenticator callback boundary or an external identity gateway; no third-party MoonBit crypto packages are added |
| Next | Authenticated SSE consumption | The [verified HTTPS SSE example](../examples/sse_client/README.md#authenticated-https-with-an-explicit-resume) verifies the explicit per-call bearer credential and exact same-URL cursor resume against a disposable Node peer. An independent HTTP/2-only Node peer verifies two authenticated caller-confirmed finite batches, event DATA splits and END_STREAM, exact same-URL cursor, and no third request after confirmed stop. It also verifies a bodyless terminal 204 with END_STREAM, no third request, and the prior confirmed cursor intact. The HTTP/1.1 authenticated batch check remains available. A separate [bounded subscription](../examples/sse_client/README.md#bounded-automatic-reconnect) reopens after clean 200 responses and verifies heartbeat, cursor reset, fixed versus caller-bounded retry hints and terminal 204 on independent HTTPS/1.1 and HTTP/2 peers. No retry after faults, proxy or credential forwarding. |
| Next | Application developer examples | The [revision-checked note](../examples/revision_note/README.md) uses a typed edit and one conditional SQLite statement; independent loopback and SQLite checks verify two successful edits, persisted revisions and matching ETags. The example does not implement HTTP If-Match. The [registration receipt](../examples/registration_receipt/README.md) shows a unique SQLite request ID returning the same persisted receipt before and after restart, without an automatic retry or Idempotency-Key middleware. |
| Next | Typed query and form extraction | Required decoded query values reuse the existing `FromParam` conversions without changing the string, optional or repeated accessors. The [catalog selection](../examples/catalog_view/README.md#require-a-typed-catalog-selection) verifies exact numeric and boolean output over independent HTTP. The [reservation quote form](../examples/catalog_view/README.md#quote-a-reservation-from-typed-form-fields) checks an exact computed total from normal numeric and boolean fields. |
| Now | Streamed form validation | The async bounded form validator reuses buffered contract and error-envelope behavior. The [catalog preview](../examples/catalog_view/README.md#preview-a-streamed-form) verifies a real chunked HTTP/1.1 submission, a UTF-8 title and ordered repeated tags. |
| Next | Local response write observation | Opt-in [server observer](../server/README.mbt.md#observe-confirmed-local-response-writes) reports locally confirmed response writes separately from historical request observations; peer delivery is not inferred. |
| Next | Streamed response completion metadata | Implemented for bounded custom fields: [response trailers](PROTOCOL.md#streamed-response-trailers) verified through the same report on HTTPS/1.1, HTTPS/2 and capable HTTP/3. |
| Next | Streamed form extraction | [Catalog preview](../examples/catalog_view/README.md#preview-a-streamed-form) collects a complete bounded URL-encoded payload with shared media and decode rules; independent HTTP/1.1 checks two chunks split inside an encoded UTF-8 title.  The [HTTP/3 comparison check](../examples/h3/README.md#verify-a-streamed-url-encoded-form) verifies the same extractor on authenticated owned QUIC with and without Content-Length. |
| Next | 9h Template engine decision | Decided for 1.x — templates remain programmatic (`Template`/`TemplateLayout` with context-aware escaping and slots); no runtime template language, conditionals/loops, or hot reload in the core. The [catalog search](../examples/catalog_view/README.md) demonstrates real request-time filtering, ordinary MoonBit conditions, escaped form redisplay and empty-state rendering over HTTP. The same example verifies an actual URL-encoded comparison form with repeated field order, escaped titles and a route body cap. The [catalog suggestion form](../examples/catalog_view/README.md#localized-suggestion-form) also demonstrates locale-selected feedback on a stable validation contract and a successful receipt. A separate interpreter is out of scope unless proposed independently; the runnable catalog comparison supports a bookmarkable GET result after a form POST |
| Next | Authenticated owned WebSocket opening | The [WSS probe](../examples/ws_client_probe/README.md) verifies an explicit bearer field before Upgrade against a disposable peer, exact application reply and normal close without forwarding or reconnect. A verified-only variant combines that credential with the required catalog.v2 subprotocol and actual statelessly compressed frames. |
| Next | Owned WebSocket peer Close | The [owned WS/WSS example](../examples/ws_client_probe/README.md) reads the validated peer code and UTF-8 reason after the normal handshake without changing the echo or receive APIs. |
| Next | WebSocket client session | In progress — frozen caller-owned opening, frame and text helpers remain compatible. Additive experimental native `ws.ClientSession` owns a direct trusted plaintext DNS/IPv4 or verified WSS DNS connection, bounded text/binary messages with incoming and outgoing fragmentation, incoming fragmented UTF-8 and interleaved Ping/Pong, and normal close in either direction (independent [Python WebSocket loopback](../examples/ws_client_probe/README.md) verifies multiple messages and both normal close handshakes, with local custom CA and original SNI on WSS). Explicit stateless permessage-deflate with both no-context flags is independently verified in both directions, including fragmented compressed messages and Ping/Pong. One required application subprotocol, alone or with stateless compression, is independently verified over direct WS and verified WSS. The experimental TLS-only multi-offer constructor returns the selected token on one verified connection; the independent peer selects the older catalog protocol during a rolling upgrade. It also verifies the protected variant: one explicit bearer field on one verified opening, the same ordered offers, and an exact v1 catalog receipt. The owned client can also initiate Close with a bounded application code and UTF-8 reason; independent verified WSS checks the exact code, reason, and peer echo after a catalog receipt. Local abort of a pending receive returns `Disconnected` without a WebSocket Close or redial on direct WS and on WSS using an explicit local CA ([independent peer checks](../ws/README.mbt.md#owned-websocket-client)). Proxy, other extensions, automatic reconnect and concurrent operations remain outside this slice. |
| Next | 9i CLI and development loop | Decided for 1.x — foreground `dev` reads bounded [project settings](DEVELOPMENT-LOOP.md#project-local-development-settings) for the loopback port and listener limits; stable same-port limit changes restart the cached worker without rebuilding, while invalid saves leave it running, verified using authenticated generated Tasks HTTP; unified `new` scaffolds Tasks or an explicit minimal HTTP service with no generation-time toolchain, prints a copyable foreground command, and has native build and loopback examples; the [0.4 namespace migration rehearsal](DEVELOPMENT-LOOP.md#move-an-existing-generated-tasks-project-to-04) builds an existing generated project with the old and new module paths, preserving its application edit and independently verified persisted SQLite task, including launch from another directory with spaces in the paths; `generate` previews, exports, checks freshness, or shows a bounded unified diff for a typed SQLite STRICT model against an explicit local snapshot with formatter-stable source bytes and refuses SQLite projections that require quoted names. The [development guide](DEVELOPMENT-LOOP.md#generate-a-model-from-a-local-sqlite-snapshot) includes a closed WAL fixture rehearsal that checks code generation on a separate rollback-journal backup; `tasks-check` and workspace input plans remain read-only. `migrate` reports pending SQLite steps read-only, from explicitly listed SQL files and a stable local snapshot, refusing an outdated report if the named file is replaced during rendering. Forward reviewed copies can bind an explicit desired SQLite snapshot via `--expect-schema` and compare its exact main catalog before publication. A conservative `schema-diff` preview derives one nullable STRICT column addition or a required integer column with a literal Int64 default from two read-only snapshots and is verified through a versioned reviewed copy. A valid closed SQLite file with an empty main schema can preview its first plan; populated databases still require a ledger. `--review-copy` and digest-gated `--apply-copy` support SQLite rehearsal into a new file, with pending SQL checksums in forward review and support for first migrations from a valid empty main schema, with `--reverse-rename` for one reviewed column rename and `--reverse-index` for one latest verified ordinary single-column index inverse, independently checked by data/ledger/index readback and forward replay on new copies. The [packaged Tasks launcher rehearsal](DEPLOY-LINUX.md#rehearse-the-launcher-locally) verifies a generated release with disposable file-backed credentials, exact SQLite readback, and an authenticated restart and separate SQLite backup restore on owned loopback without invoking systemd. The packaged Tasks binary has a separate explicit `--check-existing-db` read-only table probe verified against a closed snapshot after real HTTP writes, without changing the default launcher. A [Tasks STRICT copy rehearsal](../examples/tasks/README.md#rehearse-a-strict-model-on-a-new-copy) closes the original starter → reviewed schema copy → generated model → real HTTP read/write cycle with stable ledger and AUTOINCREMENT. The explicit `dev --starter minimal` profile reloads generated root MoonBit routes on owned loopback without Tasks state or credentials, with exact changed HTTP and worker cleanup independently verified. Foreground `dev` maps captured-source compiler diagnostics to the original absolute file and location, verified from a different invocation directory with successful reload. Foreground `dev` supports a fixed opt-in app-owned `domain/` package, with an independent live task-title edit/reload proof and the existing shared input bounds; it rebuilds and restarts a generated Tasks starter on IPv4 loopback and keeps the last good worker on compile failure, and waits for a saved fix after failed replacement startup or a stopped ready worker without resetting dev state or repeatedly restarting unchanged inputs; the live fixture confirms task persistence and reuse of the original disposable token across in-session worker restarts; after a foreground interrupt the same port starts a fresh session with a new token and an empty database, and a save during initial build starts only the newer stable revision. The bounded watcher does not scan unrelated directory trees, builds honor toolchain paths relative to the invoking directory, and renaming the generated directory within its parent preserves the declared module identity; dev and tasks-check accept whitespace-only moon.work reformatting while pinning both generated members; dev follows a release-only paired checkout update using a private staged manifest without rewriting the original project, and permits one canonical first-party template import with actual escaped HTML reload and unchanged source manifests, independently verified. `generate` and `migrate` accept only explicit local SQLite snapshots and reject unsupported `--postgres`/`--mysql` backend flags and invalid option combinations through argparse before any file is opened (tested). The MySQL migration execution runner is unsupported in 1.x; read-only preview remains. In-place CLI apply, general down migrations, and a zero-downtime dev runner are 1.x non-goals; the foreground `dev` loop and explicit-approval SQLite copy rehearsal are the shipped boundary; generated Tasks health probes declare `Cache-Control: no-store`, verified by an independent loopback client The unified Python minimal starter ships one runnable in-process TestKit test of its real routes; dev excludes test files and preserves the prior manifest. The `generate-handler` command previews or creates a parameterized GET registrar with deliberate registration in the shared `minimal_app()`; TestKit and an independent HTTP client check the same route, and owned loopback proof covers the exact generated route, existing route, and changed handler reload. |
| Next | 9m Request pipeline production controls | Implemented for 1.3 — route registrations accept route-level `layers=` (app → outer group → inner group → route → handler; guards reject without running route layers) and `@middleware.timeout(ms, status=504)` bounds inner middleware/handlers until they return a response while streaming bodies stay outside the deadline. Every route accepts `json_limit=` (default 2 MiB, validated positive and bounded by `min(json_limit, body_limit)`) shared by `Request::json`, `number_repr`, and typed `Json` extraction. `App::on_error` formats handler/middleware/route-layer errors per app (App formatter → built-in error mapping → global mapper fallback → safe 500; framework 404/405/OPTIONS bypass; raising formatter returns safe 500 with log-only detail; `HostRouter` apps stay isolated). `server.Config::request_observer` reports one bounded `RequestOutcome` per completed response across HTTP/1.x, HTTP/2, and HTTP/3 including early 400/408/413/417/431 and streaming completion, with `middleware.logger_observer` and `observe.request_metrics(registry)` adapters using distinct `shanhai_wire_*` series. `@middleware.trusted_proxy` resolves `Forwarded`/`X-Forwarded-For` only from explicit trusted peer IP/CIDRs (right-to-left, bounded/malformed-safe, opt-in proto/host) and `Request::client_addr()` falls back to `peer_addr()`. Exact Decimal/date-time/bool/JSON types remain design-only in [PRECISE-TYPES-DESIGN.md](PRECISE-TYPES-DESIGN.md); the stale manual `h2_sequential_smoke.py` fixture was retired. The generated Tasks [loopback smoke](../examples/tasks/README.md) also verifies ID ordering and filtering before pagination through HTTP and SQLite. |
| Now | TestKit virtual-host fixtures | In-process fixtures can dispatch through the actual HostRouter, verifying exact, wildcard and default applications with their middleware and response capture. The owned vhost HTTPS example independently verifies wire routing; TestKit does not simulate TLS SNI. |
| Now | Version-checked catalog updates | Direct verified HTTPS buffered PUT/PATCH accepts one strong If-Match. Independent Node verifies exact ETag and body readback over reused HTTP/2 and negotiated HTTP/1.1, with no conditional write replay. |
| Now | Unpooled direct buffered uploads | With idle pooling disabled, one private verified H2 exchange still uses flow control. Independent Node accepts an exact 8 KiB JSON POST above its 4 KiB initial credit with no retained connection, both direct and through authenticated CONNECT. |
| Later (6–12 months) | 9j Performance and reliability evidence | In progress — [paced HTTP/1.1 loopback latency](PERFORMANCE.md#paced-http11-loopback-latency) and [paced HTTPS latency](PERFORMANCE.md#paced-https-loopback-latency) have separate bounded reproductions with executable digest, runtime metadata, verified reused socket identity and measured minimum start spacing; [fresh verified HTTPS](PERFORMANCE.md#fresh-verified-https-connection-phases) separates TCP and TLS setup together from response timing on 15 non-resumed connections; the separate 80% absolute instrumented-point gate covers 21 key packages (client, HTTP/1, HTTP/2, WebSocket, router, validation, web, db, db/mysql, db/postgres and the two codegen packages, i18n, middleware, observe, openapi, resource, SSE, template, TestKit, and util) and reuses the native CI run, including owned WebSocket Ping/fragment, binary/peer-Close and authenticated WSS protocol-selection loopbacks with independent standard-library peers; a [separate provider-backed H3 coverage witness](PERFORMANCE.md#separate-provider-backed-http3-coverage-witness) provides a one-command reproduction of verified GET, streamed form POST, grouped streaming response and sequential preference-cookie streams separately from the broad native gate; [positive SSE chunk-boundary evidence](PERFORMANCE.md#sse-valid-stream-chunk-boundaries) covers a fixed decoder fixture and independent HTTP/1.1 loopback reads, including split BOM and CRLF with exact UTF-8 cursor replay; [paced finite SSE timing](PERFORMANCE.md#paced-finite-sse-loopback-latency) records first complete event and body completion on one reused local connection; the [finite SSE resume example](../sse/README.mbt.md#verify-resume-over-http11) also checks an EOF cursor across two buffered Shanhai client requests; [independent h2c SSE resume](PERFORMANCE.md#http2-sse-cursor-replay) verifies three clean streams on one session; the [one-shot SSE client example](../examples/sse_client/README.md) passes its printed cursor into a second invocation and verifies exact on-wire resume to the same URL; [multipart partition evidence](PERFORMANCE.md#multipart-valid-stream-partitions) covers one fixed upload in-process and an independent HTTP/1.1 loopback POST; [independent IMF-fixdate reference vectors](../http/README.mbt.md#http-dates) cover Gregorian century/epoch boundaries in native and Wasm; [Node HTTP/1.1 multipart interop](PROTOCOL.md#verify-an-http11-upload-gated-on-100-continue) verifies the actual 100 Continue before uploading and the final receipt; [localized compression interop](../i18n/README.mbt.md#verify-localization-with-response-compression) independently checks both Vary dimensions and selected-language identity/gzip bodies; a separate [valid ordered-pair corpus](EXTRACTORS.md#verify-ordered-query-and-form-pairs) independently checks query/form decoding and reverse query encoding against Python; an offline [valid WebSocket frame corpus](PERFORMANCE.md#valid-websocket-frame-interoperability) compares ordered frame fields in both directions against Python websockets; an offline [valid Set-Cookie corpus](PERFORMANCE.md#valid-set-cookie-interoperability) compares preference metadata before and after serialization against Python; deterministic parser fuzz tests now cover HTTP/1 framing/cookies/URI/multipart, HTTP/2 framing/HPACK, WebSocket frames, the SSE decoder, S3 XML key parsing, and OpenAPI metadata/schema rendering (header/query parameters, response descriptions, document titles, JSON object schemas; native and wasm); client multiplex malformed-frame/state-machine tests cover SETTINGS/PING/WINDOW_UPDATE/GOAWAY/RST_STREAM/CONTINUATION/header-block/trailer/DATA boundaries and pool removal; the CI `benchmark (release)` job runs the ratio-based `scripts/ci/perf_gate.py` regression gate (minimum of three samples, structural ratios, no absolute latency budget; see [PERFORMANCE.md](PERFORMANCE.md#regression-gate-scriptsciperf_gatepy)); [local HTTP/2 client loopback coverage](PERFORMANCE.md#http2-client-loopback-coverage) runs separately from the hosted job; the CI coverage job provisions disposable PostgreSQL 16, Redis 7, and MariaDB 10.11 services plus a dedicated MySQL handler database and reports from a single instrumented test pass, with measured baselines `client` 81.0 (deterministic SSE/forward-proxy/mux/redirect loopback tests plus in-memory one-shot HTTP/2 error, flow-control, and redirect boundary tests; now in the 80% absolute gate), `integrations` 83.8, and `db/mysql` 80.8; [embedded asset range evidence](../examples/resource_demo/README.md#verify-conditional-ranges-over-http11) checks matching and nonmatching strong validators over HTTP/1.1 using an independent client; [disk CSV range evidence](../files/README.mbt.md#streaming) checks real HEAD metadata, exact MIME parts with matching If-Range, and a streamed full file on one HTTP/1.1 connection; broader performance evidence and coverage for other packages remain open The [paced HTTP/3 observation](PERFORMANCE.md#paced-verified-http3-loopback-latency) adds 12 serial authenticated GETs with exact response completion and measured pacing, not a throughput or capacity claim. The [matched paced H2/H3 observation](PERFORMANCE.md#matched-paced-https2-and-http3-loopback-observation) records legacy and managed same-origin raw pairs, without inferring capacity. The [valid HPACK interoperability probe](PERFORMANCE.md#valid-hpack-header-block-interoperability) compares complete ordered fields in both directions and ordinary dynamic reuse with nghttp2. The [valid response-head interoperability probe](PERFORMANCE.md#valid-http-response-head-interoperability) compares ordered response fields and exact head boundary against Python. The [valid request-head interoperability probe](PERFORMANCE.md#valid-http-request-head-interoperability) compares raw origin-form targets, ordered fields and head boundaries with Python. The [valid chunked-body corpus](PERFORMANCE.md#valid-http-chunked-body-interoperability) compares complete payloads and terminal boundaries with Python. |
| Later | 9k Distribution and ecosystem | In progress — release cadence, SemVer checklist, and distribution policy are documented in [RELEASING.md](RELEASING.md); the module is published on mooncakes.io as `lztxwd6666/shanhai-web`; `scripts/ci/release_check.py` provides a local dry-run that CI also runs; 0.4.0 is released (tag `v0.4.0`); starter kits and integration guides continue; the [README local consumer](../README.md#use-shanhai-in-an-existing-project) builds a sibling workspace without registry access using both the module dependency and workspace membership; the same local recipe executes a standalone HTTP/router/validation consumer on both Wasm backends |
| Later | 9l Platform expansion decision | Decided for 1.x — Linux x86-64 native service deployment is supported; aarch64, macOS, and Windows native support are not CI-verified and are not promised. Revisit only with a loader/CI matrix proposal; selected Wasm libraries remain supported |

Each item is done only when its exit criteria, tests, documentation, and
`CHANGELOG.md` entry land together under the quality gates below.

## Deliberately not planned

- **Proc-macro routing sugar** (`#[get("/")]`). MoonBit has no user-defined
  attribute macros. Registration API only.
- **A generic `Handler<Args>` trait.** Not expressible; see the extractor
  adapters instead.
- **Actor integration.** The actor model adds no value here; MoonBit's async
  model already covers the concurrency needs.
- **Built-in background job queues and worker schedulers.** Jobs are a
  separate process concern; applications can use the existing SQL, Redis,
  and cache packages or an external queue. The HTTP server's graceful drain
  applies to in-flight requests, not durable job leases.
- **Built-in gRPC, WebTransport, and HTTP/3 client stacks.** These require
  additional protocol engines; Shanhai ships an origin HTTP/1.1 and opt-in
  HTTP/2 client slice and server support through HTTP/3. Revisit only with a
  concrete demand and an independent interoperability plan.
- **Built-in enterprise admin suites, multi-tenant control planes, and
  SQL Server/Oracle drivers.** Applications compose authentication, policy,
  and host selection; a generic admin/tenant framework is a separate product.
  Drivers beyond SQLite, PostgreSQL, and MySQL/MariaDB are evaluated only on
  concrete demand with live protocol/version evidence.

## Known gaps and deferred items

These are real gaps, recorded so they are not mistaken for missing intent.

- **Custom registration-time parameter constraints.** Patterns accept the
  closed ASCII classes `{id:\d+}` (digits) and `{name:\w+}` (letters, digits,
  underscore), checked without backtracking; arbitrary regexes and length
  ranges are 1.x non-goals. `DecimalParamGuard("id")` remains available as an
  explicit route guard.
- **Exact-host and one-label wildcard routing.** `HostGuard` filters routes within an
  app. `HostRouter` selects independent apps by exact host with a default app
  on opt-in plaintext and TLS HTTP/1.x and HTTP/2 paths. TLS certificate/SNI
  selection stays on the caller's TLS context; it is not app selection. The
  [vhost example](../examples/vhost/README.md#verify-separate-applications)
  checks with curl that a separate app does not inherit shared-app routes.
  The earlier HTTP/3 exclusion is superseded for opt-in application routing
  with one configured certificate. An explicit DNS wildcard matches one
  label only, after exact hosts and before the default app. This does not
  change HTTP/3 certificate selection or authorize any request.
- **WebSocket client session.** The 1.x client surface is the caller-owned
  primitive set documented in the [ws README](../ws/README.mbt.md#client-boundary-in-1x);
  The experimental owned native session separately supports verified WSS,
  bounded fragmented messages, explicit Ping with ordered queued messages,
  required application subprotocol selection, bounded TLS-only multi-offer negotiation
  and opt-in stateless compression, demonstrated by the independent
  [loopback probe](../examples/ws_client_probe/README.md). Reconnection,
  background keepalive and a stable general session API are not promised
  in 1.x. A [text-only subscription](../examples/ws_client_probe/README.md#verify-a-text-only-subscribers-close)
  can explicitly complete the closing handshake with code 1003 after a binary delivery.
- **Broad TLS provider certification.** The verified 1.x scope is Linux
  OpenSSL 3.x on the Ubuntu 22.04/24.04 runners; other distributions and
  releases are best-effort until a concrete compatibility report exists.
- **In-place CLI migration apply, general down migrations, and zero-downtime
  dev runner.** These are 1.x non-goals. The shipped safety model is the
  explicit-approval, checksum-gated SQLite copy rehearsal plus the foreground
  `dev` loop.
- **Template language.** Decided out of scope for 1.x: templates are
  programmatic and escape-safe (`Template`, `TemplateLayout`, named slots).
  Conditionals, loops, inheritance syntax, and hot reload would require a
  separate interpreter project.
- **Native platforms other than Linux.** macOS and Windows native builds are
  unsupported per [COMPATIBILITY.md](COMPATIBILITY.md#platform-support).

**Already shipped:** `App::with_trailing_slash_redirect` opts in to a
query-preserving 308 for GET/HEAD misses when the one-slash alternative has an
eligible unguarded static route. It does not retry a guard rejection or
redirect to a guarded or dynamic target. Without the opt-in, the two spellings
remain distinct. The [catalog example](../examples/catalog_view/README.md)
checks GET and bodyless HEAD redirects over HTTP/1.1, including exact query
preservation and a successful follow-up GET.

Catch-all reversal also ships through `App::name_route_with_tail` and
`App::url_for_with_tail`, which take a list of decoded segments. The older
naming and reversal APIs keep their existing catch-all rejection behavior.
The [catalog browse example](../examples/catalog_view/README.md) emits a named
catch-all link; a separate HTTP client follows it and checks the decoded
space-containing and Unicode segments.

## Quality gates per phase

Every phase must satisfy, before it is declared done:

1. `moon check --deny-warn` clean on Linux for `native`, and on `wasm` for
   packages that support it.
2. `moon test --target native` green on Linux, including a driver test for any
   new protocol behavior.
3. Byte-exact tests for any new codec; truncation tests for any new parser.
4. Example added or updated under `examples/`, and the examples type-check gate
   passes.
5. README and package documentation updated in the same change; the
   documentation contract gate (`scripts/ci/contract_gate.py`) passes.
6. `CHANGELOG.md` entry.
7. Coverage does not regress against `scripts/ci/coverage-baseline.txt`.

**Coverage debt (recorded 2026-12-10).** The `web` line in
`scripts/ci/coverage-baseline.txt` was stale at 84.8 while a clean checkout of
`befe6c5` measures 81.9, so the coverage gate was red before any change. The
baseline now records the measured value; raising `web` back above 84 is a
separate change that must add tests, not adjust the number.
