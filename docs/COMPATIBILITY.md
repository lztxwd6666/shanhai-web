# Compatibility and versioning

Shanhai is at 1.4 on the source line; the mooncakes.io release is 0.4.0 because
the registry currently rejects major versions above 0. This file says what the
1.x promise covers, so users can decide whether to depend on it and what a
release costs them. Security defaults and
their pinned negative tests are summarized in
[SECURITY-MATRIX.md](SECURITY-MATRIX.md).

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
| `router` | high | Pattern syntax and precedence are documented and stable. Paths are matched on a canonical (percent-decoded once) form. |
| `util` | medium | Small helpers; SHA-1/HMAC are protocol-driven and stable. |
| `web` | **medium** | The framework layer is where the API will still move. |
| `server` | medium | The driver works; timeouts and graceful drain are settled. Explicit [native listener profiles](../server/README.mbt.md#load-nonsecret-listener-settings) are supported for generated Tasks and minimal services. The API may still move. |
| `server/tls` | medium | Hand-rolled OpenSSL binding; Linux OpenSSL 3.x is verified, supports TLS 1.2/1.3, ALPN, mTLS, SNI, and live `Context::reload`; the `Conn` API may still evolve within 1.x. |
| `files`, `middleware`, `observe` | medium | Feature-complete for Phase 1; extension points will be added. |
| `sse` | medium | Server event framing/streaming is settled; `Client::consume_sse_once` is a direct plain HTTP/1.1 one-response boundary. See [native client modes](../client/README.mbt.md#consume-one-sse-response) for verified HTTPS, caller-confirmed finite batches and bounded same-URL subscriptions. |
| `ws` | medium | Server framing/handshake/compression are settled; normal handler return allows a bounded 1000 ms cooperative Close write/reply grace; cancellation attempts one bounded 1001 write if open. The frozen client helpers remain lower-level primitives, with an additive experimental owned `ClientSession` for plaintext/WSS, fragmentation, Ping/Pong, subprotocols and stateless compression. |
| `db` | medium | SQLite (`dlopen`), PostgreSQL (wire protocol v3), and MySQL/MariaDB (`dlopen`'d `libmariadb`); the `Value` model is stable. |
| `client` | medium | Start with `Client::send` for buffered HTTP. See [limits by transport and method](#client-transport-boundaries). |
| `db/postgres`, `db/mysql`, `redis`, `cache`, `storage`, `template`, `quic`, `http2` | medium | Shipped and tested; extension points and protocol edge cases will add API. `db/mysql` typed tables include the shared `@db.Filter` helpers; `update_get`/`delete_get`/`insert_get_atomic` and the migration execution runner are explicitly unsupported in 1.x (see [DATABASE.md](DATABASE.md#typed-table-capability-matrix)). |
| `i18n`, `resource` | medium | Shipped and tested; extension points will add API. |
| `openapi` | medium | Explicit named-operation documents and fragments; no automatic route or handler inference. |

## Scope decisions for 1.x

- **Authentication:** built-in verifiers are Basic, Bearer/async Bearer
  callbacks, and `jwt_hs256` (HS256 only; non-HS256 `alg` is rejected and
  locked by a regression test). JWKS/RS256, OIDC discovery, and OAuth2 flows
  are not built-in 1.x features; use the application-owned verifier or
  authenticator callback boundary, or an external identity gateway.
- **MySQL data layer:** the shared `@db.Filter` helpers ship, but
  `update_get`, `delete_get`, `insert_get_atomic`, and the migration execution
  runner are explicitly unsupported in 1.x (MariaDB 10.11 lacks
  `UPDATE ... RETURNING`, Oracle MySQL 8 lacks `RETURNING`, and MySQL DDL
  implicitly commits). `scripts/shanhai.py generate` and `migrate` accept
  explicit local SQLite snapshots only and have no PostgreSQL/MySQL backend
  flags.
- **Request transactions:** `sqlite_transaction_handler`,
  `postgres_transaction_handler`, and `mysql_transaction_handler` expose
  explicit Commit/Rollback decisions with buffered responses; their
  per-backend cleanup differences are fixed in the
  [behavior matrix](../integrations/README.mbt.md#request-transaction-handler-behavior-matrix).
- **OpenAPI:** explicit named-route metadata only; handler reflection and
  automatic inference are out of scope. Root rule request validation
  (`Request::validate_json_rule`) and the compatible object wrapper both use
  explicit shared validation, not inferred contracts.
- **WebSocket client:** the `ws` client helper surface is frozen for 1.x as
  caller-owned, lower-level primitives (opening request/response validation,
  one-shot opening exchange, complete uncompressed text frame decode, masked
  text encode, and control frames). An additive experimental native
  `ws.ClientSession` provides owned plaintext/WSS sessions, incoming and
  bounded outgoing fragmentation, Ping/Pong, ordered subprotocol offers and
  opt-in stateless permessage-deflate; it is outside the 1.x stability
  promise. Direct plaintext sessions accept bracketed numeric IPv6 with
  a separate port, independently verified on IPv6-only loopback; verified
  WSS retains its DNS-hostname boundary. Explicit local abort retires the
  connection and wakes a pending receive on direct WS and on verified WSS; the [loopback checks](../ws/README.mbt.md#owned-websocket-client)
  observe no WebSocket Close or redial for this receive case. On direct WS,
  aborting after the peer receives the client's Close but before it replies
  interrupts `close_with` with `Disconnected`, not a peer Close receipt.
  These checks do not specify a TLS shutdown alert. Automatic reconnection,
  proxies, other compression modes and concurrent operations are not promised;
  use the frozen primitives directly or an external client for those cases.
- **Routing:** arbitrary regex path constraints and broader host wildcards are
  non-goals. Explicit `*.example.test` host registrations match one DNS label
  after exact-host lookup and before the default app. The pattern suffix
  must contain at least two ASCII DNS labels, no port, and a final label
  containing an ASCII letter; the normalized host is at most 253 characters.
  The closed linear-time classes `{id:\d+}`/`{name:\w+}` and
  opt-in exact-host selection are shipped. HTTP/3 host application
  routing uses one configured certificate; certificate selection by SNI is
  not part of that listener.
- **TLS providers:** verified scope is frozen to Linux OpenSSL 3.x on the
  Ubuntu 22.04/24.04 runners; other distributions and releases are best-effort
  until a concrete compatibility report exists.
- **Migrations and development loop:** in-place CLI migration apply, general
  down migrations, and a zero-downtime dev runner are 1.x non-goals. SQLite
  copy rehearsal keeps explicit review and approval, and `dev` stays a
  foreground rebuild/restart loop.
- **Distribution:** published on mooncakes.io as `lztxwd6666/shanhai-web`,
  with tagged source checkouts also supported. Release dry-run, contract
  gates, and local package checks never create tags, push, or publish;
  `moon publish` is an explicit maintainer action.

## Behavior changes in 1.x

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
- **Out-of-range `SHANHAI_*` values are startup errors.** `Config::from_env`
  rejects `SHANHAI_PORT` outside `1..65535`, and `SHANHAI_MAX_CONNECTIONS` or
  any of the three timeouts below `1`, with a `StartError` naming the variable
  and the constraint, before any listener is bound. Previously a zero timeout
  expired every request immediately and a non-positive connection cap aborted
  the process.
- **Session cookies** carry `iat`/`exp` inside an HMAC-SHA256 signature; the
  previous format is rejected, so existing sessions re-authenticate.
- **Compression** leaves `206`, `no-transform`, and already-encoded bodies alone
  and emits exactly one `Content-Length`.

## Platform support

Linux is the only officially supported OS for the native runtime and service
deployment. You can experiment with native builds on other operating systems,
but neither a successful build nor a source code path implies support.

| Target | Status |
|---|---|
| `native` on Linux | Supported for running and deploying services. |
| `native` on macOS, Windows, or other operating systems | Unsupported. |
| `wasm` | Selected packages support this backend, including `http`, `http2`, `router`, `util`, `files`, `sse`, `template`, `validation`, `web`, `testkit`, `i18n`, `resource`, `openapi`, and the in-process [cache](../cache/README.mbt.md) (not Redis). This does not include the HTTP server or socket transports. |
| `js` | not tested |
| `wasm-gc` | [HTTP/1 wire codecs](../http/README.mbt.md), [HTTP/2 framing and HPACK](../http2/README.mbt.md), [route matching](../router/README.mbt.md), and [validation](../validation/README.mbt.md) from source. No socket service or browser runtime is promised. |

The module's [target declaration](../moon.mod) permits `native`, `wasm`, and
`wasm-gc`; individual packages are narrower. For example, the
[server](../server/moon.pkg), [middleware](../middleware/moon.pkg),
[observability](../observe/moon.pkg), and [Redis client](../redis/moon.pkg)
declare native-only support. To run an independent local Wasm consumer of
the in-process cache, use `python3 -B scripts/check_local_consumer.py --wasm-cache`
from a Git checkout. It renders once, reads the hit, then refreshes after a real
TTL expires under MoonBit's host clock. This does not require Redis.

[TestKit](../testkit/moon.pkg) can dispatch through an App on linear Wasm.
The [loopback App example](../scripts/wasm_http_host/app/README.md) sends a
binary note to one running guest and reads it back over HTTP. Python owns the
socket; the guest has no network permission and produces the response. This
does not extend `web` or `testkit` to Wasm-GC: the core async runtime used by
these request deadlines has no working Wasm-GC timer.

To run one example from the repository root, without binding a listener:

```sh
moon test testkit/query_fixture_test.mbt --target wasm --frozen --deny-warn
```

This checks query handling through the app. It does not test network I/O
or establish that a full service can be deployed on Wasm.

To verify that a separate project can consume the published namespace
from local source, run either command from a Git checkout:

```sh
python3 -B scripts/check_local_consumer.py --wasm
python3 -B scripts/check_local_consumer.py --wasm-gc
```

Python's standard HTTP client serializes a complete request head without opening
a socket. A separate MoonBit application parses those bytes, checks the method,
host and query, matches an order route and validates the captured ID. It must
print `orders/42` under `moonrun` on the selected backend. Neither command
installs a registry artifact or starts a server.

The Wasm-GC HTTP packages use standard ASCII casing; HTTP dates use the standard
wall clock. The [HPACK interoperability check](PERFORMANCE.md#valid-hpack-header-block-interoperability)
compares Wasm-GC header blocks with nghttp2, without sockets.
The separate `util` package is not enabled: this core target does not provide
the entropy its token and password helpers need. No weaker source is substituted.

For Wasm-GC, run `moon test validation --target wasm-gc --frozen --deny-warn`
and `python3 -B scripts/wasmgc_validation/verify.py`. The latter runs an
[external application](../scripts/wasmgc_validation/README.md) that validates
real JSON arguments, including Unicode length and typed field errors. Its
workspace selects this source checkout, not the published registry artifact.

For a real HTTP request handled across a host boundary, the
[Wasm host example](../scripts/wasm_http_host/README.md) passes an incoming
target from Node to one compiled Wasm guest for route matching and validation.
Node owns the loopback socket, method handling and response framing; the guest
has no network import. A curl fixture checks both successful and error
responses, including with a Wasm-GC guest on Node 24. This is not a guest-owned
socket server or a WASI HTTP adapter.

## Database providers

The native database tests use the system SQLite shared library, PostgreSQL 16,
and MariaDB 10.11 in CI. The `db` job is pinned to Ubuntu 24.04 (system SQLite
3.45.x); local verification on Linux x86-64 recorded SQLite 3.45.3. Version-
dependent SQLite features follow [DATABASE.md](DATABASE.md): `RETURNING`
requires 3.35+, and SQLite code generation requires STRICT tables (3.37+).
Scalar aggregate HAVING queries with `Question` placeholders are rejected with
`DbError::Invalid` before any SQLite call because SQLite requires GROUP BY;
`Dollar` (PostgreSQL) style keeps that syntax.

The `db` CI job provisions `postgres:16` for PostgreSQL and `mariadb:10.11`
for MySQL/MariaDB live tests. Local runs need the same services configured
through `SHANHAI_PG_*` and `SHANHAI_MYSQL_*` to match CI evidence.

## Native TLS and QUIC providers

Install the shared libraries in the **runtime** image, not only in the build
image. The matching version of a command-line tool in the build image is not
evidence that the running process can load the intended library.

| Feature | Runtime requirement | Verification scope |
|---|---|---|
| HTTPS over TCP | System OpenSSL shared libraries; the TLS adapter loads libssl dynamically. | Supported on Linux with OpenSSL 3.x. Verified by the Ubuntu 22.04/24.04 `tls-provider-matrix` CI jobs and local OpenSSL 3.0.18/3.5.10 observations: TLS 1.2/1.3, ALPN h2, mTLS, SNI chains, restart replacement, and live `Context::reload`. Validate the selected OpenSSL provider in the deployment image; OpenSSL 1.1 is not a support claim (context-only harness observation). |
| HTTP/3 over QUIC | A loadable libquiche shared library. Set `SHANHAI_QUICHE_LIB` to the intended absolute library path. | [GitHub-hosted Ubuntu 24.04 x86-64 verification](https://github.com/lztxwd6666/shanhai-web/actions/runs/49939162098/job/153922363671): libquiche 0.30.1 built from Cloudflare commit `7ccccc7b7f4bd4ec6bc70219fdbe491024f5cb0b`; aioquic 1.9.3 decoded real localhost HTTP/3 responses. |

This records one verified combination, not a version range, distribution
matrix, or deployment certification. Check the native libraries and verify
the enabled protocols in each target image.

Applications can call `@tls.check_provider_policy()` before binding a listener
to check whether the loaded OpenSSL provider accepts the default server
context policy. The check needs no certificate or key and opens no connection;
it does not establish an OpenSSL version floor or validate a handshake.

### Verified native TLS loopback observation

On Linux x86-64, the native HTTPS example loaded OpenSSL 3.5.10. A separate
CPython 3.12.16 client using OpenSSL 3.5.10 rejected a wrong DNS name and an
unrelated CA, then received a verified TLS 1.3 HTTP/1.1 200 and clean TLS
closure. A separate verified connection negotiated `h2` and received server
SETTINGS. Reproduce with `moon build --target native examples/https` followed
by `python3 -B scripts/load/tls_verified_loopback.py` on an isolated machine.

The standalone `--provider-only` check reads the running example's opt-in
startup diagnostic from `@tls.library_version()` and cross-checks it against
the Linux process's mapped libssl. On this runtime both reported OpenSSL
3.5.10, independently of the Python peer's library string. Two ordinary
HTTPS GETs pinned separately to TLS 1.2 and TLS 1.3 returned HTTP/1.1 200,
the exact body, and a clean TLS close. This measures one runtime, not a
minimum version or a supported provider range.

Run the same script with `--full-h2` to reproduce an independent HTTP/2
exchange. Verified curl 8.14.1 with nghttp2 1.64.0 decoded a full HTTP/2 200
and the expected body on the same OpenSSL 3.5.10 runtime.

With `--tls12`, an independent client pinned to TLS 1.2 verified the
certificate and DNS name, received the expected HTTP/1.1 200 response and
body, and observed clean TLS closure. The server again used OpenSSL 3.5.10.
With `--tls12 --full-h2`, the same Linux x86-64 server provider and
curl/nghttp2 combination also returned HTTP/2 200 and the expected body
in two verified exchanges, one pinned to TLS 1.2 and one pinned to TLS 1.3.
Adding `--mtls` also verified HTTP/2 200 and the expected body with a trusted
fixture client certificate, pinned separately to TLS 1.2 and TLS 1.3 on the
mutual-TLS listener. These are positive exchanges on one provider, not a
verified OpenSSL release range.

The same verified runtime served a TLS 1.3 mutual-TLS HTTP/1.1 request and
refused anonymous and unrelated-CA clients without sending application
bytes (`--mtls`). With `--restart-cert`, a fresh listener rebound the same
owned loopback address and port, then served a different configured leaf
from the same fixture CA. Both listeners returned HTTP 200
over connections that verified the same DNS name and matched the configured
leaf exactly. This verifies certificate replacement on restart, not hot reload
or continuity. Startup through `run_tls` distinguishes a missing OpenSSL library from a
found library missing a required TLS adapter symbol. It does not infer
version compatibility from the library filename.
With `--mtls --full-h2`, the same curl build used a fixture client certificate
and verified the server CA and DNS name, receiving an exact HTTP/2 200
response on the mutual-TLS listener. This covers one provider with one
positive mTLS HTTP/2 exchange, not a supported version range. The
`tls-provider-matrix` CI job runs the full loopback verification (`--full-h2
--mtls --tls12 --restart-cert --live-reload`) on Ubuntu 22.04 and 24.04
runners. On commit `0b9289a`, [Ubuntu 22.04 with OpenSSL 3.0.2](https://github.com/lztxwd6666/shanhai-web/actions/runs/51144431469/job/157948316928)
and [Ubuntu 24.04 with OpenSSL 3.0.13](https://github.com/lztxwd6666/shanhai-web/actions/runs/51144431469/job/157948316665)
both passed the provider job, including live reload. The earlier
[run 50265127493](https://github.com/lztxwd6666/shanhai-web/actions/runs/50265127493)
on `71bc4d0` passed both provider jobs before the workflow added the
`--live-reload` option. The Linux OpenSSL 3.x adapter is supported within the
scope above; these observations are not a blanket claim about every
OpenSSL release.

The manual `server/tls_client_interop/memory_bio_smoke.py --shanhai` fixture
also verified the opt-in Shanhai HTTPS HTTP/2 GET and bounded POST against Node on Linux.
It uses an explicit fixture CA and requires the DNS SAN and exact `h2` ALPN.
With `--default-roots`, the same fixture checks OpenSSL's default loader
using an isolated test bundle, not the distribution's installed trust store.
`Client::send_https2_once` is a native, directly addressed, verified GET or bounded POST.
The default `Client::send` now uses multiplexed verified HTTPS/2 for eligible
direct requests while retaining HTTP/1.1 for legacy/fallback shapes. See
[Client transport boundaries](#client-transport-boundaries) for the verified
multiplexing, streaming upload, proxy authentication, and one-shot API scope.

### Client transport boundaries

The bounded SSE batch client accepts a bodyless 204 as a terminal
response. It retains the last confirmed cursor and stops with `NoProgress`
without reconnecting. The independent Python TLS
HTTP/1.1 fixture and the independent Node HTTP/2-only fixture verify this
with owned localhost peers and explicit fixture trust. The H2 response ends
in HEADERS without Content-Length or DATA. The one-response APIs remain
200-only. The separate [bounded subscription](../client/README.mbt.md#bounded-reconnecting-subscription)
reopens after clean 200 completion, including an idle batch. On direct
trusted plaintext HTTP/1.1 a 200 with neither length nor transfer coding
can complete at ordinary TCP EOF; it does not prove that all intended
bytes arrived. The plaintext one-response and confirmed-batch boundaries
remain fixed or chunked only. A verified HTTP/2
peer that grants no initial stream and gracefully retires at cutoff 0 before
any request is sent can be replaced once within that same dial budget.
Already-sent requests and transport errors are not retried. Its default delay stays fixed. An optional caller-selected
ceiling enables `retry:` hints only for clean completions, within the caller's
positive floor, ceiling and total deadline. This does not extend the
one-response stability promise.

- **Buffered HTTP and multiplexed HTTPS/2.** `Client::send` uses pooled HTTP/1.1
  or verified HTTPS/2 for [eligible request shapes](../client/README.mbt.md#default-https-protocol-selection).
  A legacy response body delimited by socket EOF is not placed in the idle
  pool, even without an explicit close field. HEAD, 204 and 304 retain
  head-delimited response semantics. On Linux a direct verified H1
  idle lease with already queued data or EOF is conservatively retired
  before buffered mutation bytes; a quiet or unavailable passive check
  retains the existing path. This is not an active liveness guarantee.
  Method, conditional headers and `X-Request-Id` have bounded forms.
  Bodyless OPTIONS capability discovery retains its method across 301/302.
  GET and HEAD can select one bounded language tag, optionally with one entity-tag
  validator; bounded closed, open-ended or positive suffix range selection
  (ASCII case-insensitive byte unit) remains GET-only. An explicit bounded Bearer
  header goes to the verified origin, including through configured
  CONNECT; proxy authentication is separate. Eligible direct HTTPS/2 requests share one
  HTTP/2 session per origin and trust key; a valid bounded jar `Cookie` (at
  most 4096 UTF-8 bytes) participates per dispatch without the pooled session
  owning cookies. Concurrent streams honor peer
  `SETTINGS_MAX_CONCURRENT_STREAMS`, `SETTINGS_INITIAL_WINDOW_SIZE`,
  `WINDOW_UPDATE`/flow credit, and `SETTINGS_MAX_FRAME_SIZE`; PING is answered,
  GOAWAY drains and is replaced on reuse (idle reuse probes before dispatch),
  RST_STREAM fails only its stream, response trailers are accepted, timeouts or
  cancellation send RST_STREAM through protected cleanup, and server disconnect
  removes the pool entry. Idempotent GET/HEAD may retry once after a closed or
  GOAWAY transport failure; non-idempotent POST is never retried after a send
  attempt. `scripts/load/client_default_loopback.py` runs these scenarios plus
  flow-controlled large responses and uploads against an independent Node.js
  HTTP/2 server.
- **Buffered upload without idle pooling.** Eligible direct negotiated
  HTTPS/2 buffered uploads use peer flow credit even with
  `max_idle_per_host: 0`; one private exchange retires instead of entering the
  pool. Explicit one-shot helpers retain their initial-window restriction.
- **Stream the request, buffer the response.** `Client::send_h2_upload` is the
  explicit direct verified HTTPS/2-only path; flow credit bounds producer pulls.
  Use [`send_upload`](../client/README.mbt.md#stream-a-known-length-http-upload)
  for a known length or [`send_stream`](../client/README.mbt.md#stream-an-upload-whose-length-is-not-known)
  when the length is unknown. Both support bounded POST/PUT/PATCH shapes on
  verified HTTPS (direct or configured CONNECT) and trusted-network cleartext
  HTTP/1.1 (direct or configured forward proxy). Verified HTTPS also accepts
  one explicit bounded origin Bearer per request; it is not sent to the CONNECT
  proxy or retained for later requests, and H2 encoding is never indexed.
  Cleartext and the explicit H2-only upload retain their Accept-only shape.
  The producer is never replayed; there is no automatic retry, redirect or
  direct fallback. An eligible direct
  HTTPS/2 upload can borrow an idle session exclusively. On Linux, direct HTTPS
  can also borrow a clean idle H1 connection or return a clean cold H1/H2
  connection. Cleartext and CONNECT uploads retire their connections.
- **Stream the response.** [`receive_stream`](../client/README.mbt.md#consume-a-response-without-buffering-its-body)
  handles a bounded GET on a private verified HTTPS H1/H2 connection, direct
  or through CONNECT, with an optional explicit Bearer header. A trusted HTTP
  forward proxy can carry a headerless GET with opt-in scoped cookies only.
- **Stream a POST, then its response.** [`exchange_stream`](../client/README.mbt.md#stream-a-post-and-its-response-on-one-connection)
  sends a bounded known-length POST and streams the framed final response on
  one private connection: verified HTTPS direct or through CONNECT, or trusted
  HTTP through a configured forward proxy. It does not pool, replay, retry
  or follow redirects; the buffered APIs retain their own rules.
- **Proxy authentication.** `Client::proxy_auth(username, password)` adds HTTP
  Basic `Proxy-Authorization` only to CONNECT or forward-proxy requests, never
  origin requests; invalid input is rejected, 407 yields a diagnostic
  `ClientError::Connect`, and there is no direct fallback or credential
  logging. Forward plain HTTP and CONNECT tunnels are both verified against an
  independent Node.js proxy fixture with wrong and correct credentials. The
  configured CONNECT path for buffered `Client::send` admits eligible
  verified HTTPS GET, HEAD, bodyless OPTIONS with supported request metadata,
  bodyless DELETE, empty POST, and bounded POST/PUT/PATCH with Content-Type.
  Buffered HTTP/2 uploads use the origin's flow control inside one verified
  tunnel rather than requiring the entire body to fit the initial window.
  Direct-only metadata remains
  excluded; plain HTTP and out-of-shape requests fail before dialing. The
  explicit streaming upload paths above have their own CONNECT contracts.
  [Trusted plain HTTP forwarding](../client/README.mbt.md#configure-plain-http-forwarding-on-the-default-client)
  accepts a bounded buffered POST without replaying its body on 307/308.
- **One-shot HTTPS/2, forward proxy, and SSE APIs.** `send_https2`,
  `send_https2_once`, `send_https2_follow_same_origin`, `http2_get_once*`,
  `HttpForwardProxy::exchange_once*`, and `Client::consume_sse_once` are explicit
  caller-owned boundaries with fixed limits, not silently upgraded default
  paths. `consume_sse_once` is permanently one direct trusted plain HTTP/1.1
  chunked or fixed-length response: HTTPS, configured proxies, redirects,
  cookies, automatic reconnect/backoff, and connection reuse are rejected or undocumented and
  locked by `client/sse_once_wbtest.mbt`. The separate additive
  `Client::consume_sse` entry also supports direct verified HTTPS, negotiating
  HTTP/2 or HTTP/1.1 on one connection with
  original DNS/SNI and system or custom roots, preserving the one-response
  cursor/framing semantics. It does not add proxies, cookie handling,
  reconnect, or plaintext fallback; the frozen plaintext entry is unchanged.
- **WebSocket client.** The 1.x boundary for `ws` client helpers is frozen:
  `generate_client_key`, `build_client_opening`, `validate_client_handshake`,
  `exchange_client_opening`, `decode_client_text`, and `encode_client_text`
  are lower-level, caller-owned primitives, not a high-level session API; TLS
  integration, reusable sessions, reconnection/cancellation, fragmentation
  assembly, and permessage-deflate negotiation are outside the 1.x promise
  (`ws/client_boundary_test.mbt` locks the complete-frame, extension-free
  limits, and the [loopback probe](../examples/ws_client_probe/README.md)
  covers one verified control exchange). An additive experimental native
  `ws.ClientSession` now owns a direct plaintext or verified no-ALPN WSS connection and bounded text/
  binary exchange with incoming and bounded outgoing fragmentation, Ping/Pong and normal close.
  After a valid delivery, the application can explicitly choose Close 1003
  (unsupported type), 1008 (policy), or 1009 (too large for the application).
  The session does not apply those application rules itself.
  The frozen helper signatures and limits above are unchanged. The WSS path has a local custom-CA HTTP/1 interoperability proof, not a
  general TLS provider matrix. A separate experimental owned connect_deflate mode requires both no-context
  flags. The experimental TLS-only `connect_tls_protocols` offers one to eight
  distinct subprotocol tokens and returns the selected token on a single
  verified connection, without compression or redial. Other compression
  modes, proxy, reconnect and simultaneous operations are not promised.

### Live certificate reload

`Context::reload(cert_path, key_path)` builds and fully validates a replacement
context (policy, ALPN h2, client-certificate policy, and all registered SNI
host certificates) before swapping the handle. A missing/mismatched/invalid
pair raises an error and leaves the listener serving with the previous leaf.
New connections use the replacement while established connections retain
their negotiated state; retired contexts stay alive until `Context::close()`.
`python3 -B scripts/load/tls_verified_loopback.py --live-reload` verifies
successful replacement, rejected invalid input with old-leaf continuity,
an established keep-alive connection retaining its old state, concurrent
connections across a replacement, and SNI-only rotation without changing
the default leaf, all within one listener process on a loopback port. Add
`--mtls` to verify the same HTTP/1.1 rotation with a trusted client certificate
against a listener configured to require it. With `--reload-h2` added, curl
verifies fresh mTLS HTTP/2 200 responses for both DNS names before and after
rotation, with CA and hostname validation plus a pin for each configured key.
The separate `python3 -B scripts/load/tls_reload_h2_session.py` check uses
Node to verify two GETs on one mTLS HTTP/2 session spanning successful
default certificate rotation. That connection retains the original leaf;
a fresh CA- and hostname-verified session presents the new leaf and serves
a GET. Run the same check with `--sni-only` to rotate the alternate leaf
while its established session keeps the old leaf. A fresh alternate session
serves a GET with the new leaf, while a fresh default session serves a GET
with the unchanged default leaf. Use `--sni-tls12` to repeat that alternate
rotation with TLS 1.2 pinned by Node and verified on the retained alternate
and both fresh sessions. Run it with `--shutdown` to verify that a
Node client on an idle, verified TLS 1.3 mTLS HTTP/2 session receives
`GOAWAY(NO_ERROR)` covering its completed GET when the listener receives
SIGTERM. That HTTP/2 check does not cover active-stream draining or TLS
`close_notify`. Separately, `python3 -B scripts/load/tls_close_notify.py`
verifies the exact HTTP/1.1 response and orderly TLS EOF on each of two
independent loopback mTLS connections, pinned to TLS 1.2 and TLS 1.3. The
Python peer validates the local CA and hostname, supplies the trusted client
certificate, checks ALPN, and treats a TCP EOF without `close_notify` as a
failure. These local checks do not expand the verified provider range.

## OTLP access logs

The native [access logs exporter](../observe/README.mbt.md#export-bounded-otlp-access-logs)
sends caller-drained OTLP/HTTP JSON batches. Records cover registered route
dispatch, not arbitrary application messages or wire completion; they omit
concrete paths and request data. Correlation uses the local server span
when tracing wraps the log layer. No background flushing or retry is provided.

## OpenAPI scope

Use [`named_route_document`](../openapi/README.mbt.md#openapi-for-named-app-routes)
to assemble an OpenAPI 3.0.3 document for explicitly selected named App
routes. It supports GET, HEAD, POST, PUT, PATCH and bodyless DELETE on
static paths and paths with single-segment captures. The App supplies
canonical paths, methods, and path captures; catch-all patterns and
other methods are out of scope. HEAD must be explicitly registered and
its responses do not carry content schemas.

Request and response metadata are supplied by the application. Shared
`JsonObjectContract`s can describe JSON object bodies and responses.
Its [media declarations](../openapi/README.mbt.md#explicit-request-and-response-media)
accept explicit schemas keyed by media type, for example a top-level
JSON array request or a `text/plain` response. [Response headers](../openapi/README.mbt.md#declaring-response-headers)
are explicit per operation and status. String `query_contracts`
can describe parameters on any supported operation; the older `query_fields`
option is GET-only. [String header contracts and fields](../openapi/README.mbt.md#header-parameters-and-validation)
work on selected operations, subject to name, duplicate and reserved-header
checks. The application still decodes and validates input explicitly,
for example with `Request::validate_json` for JSON object contracts.

Use [`audit_named_route_document`](../openapi/README.mbt.md#auditing-route-coverage)
to check the generated document against the final App's route registrations.
For equivalent dynamic paths on different methods, the default builder keeps
the first selected template's names; capture positions and operation-specific
constraints still agree with their individual registrations. The audit requires
an exact bound operation at that Path Item before crediting a local rename.
It checks bindings, methods and canonical paths, counts aliases once
per registration, and reports gaps or explicit exclusions. It does not
infer schemas, inspect handlers, install validation, or replace an OpenAPI
validator. Standalone body fragments still do not check the route method.

CI runs the pinned `openapi-spec-validator==0.7.1` against the
[checked-in fixture documents](../examples/openapi_fixture/README.md#independently-check-the-document-structure).
Separately, the [local loopback fixture](../examples/openapi_fixture/README.md#verify-against-a-live-loopback-service)
can run that validator on the exact served `/openapi.json` bytes using
`--standard`, then check actual HTTP behavior against that document.
These checks do not establish full OpenAPI conformance.

## MoonBit toolchain

Shanhai tracks the stable toolchain; a toolchain upgrade that changes behavior
is treated as a breaking change and gets a `CHANGELOG` note.

Two toolchain facts that have already shaped the API:

- Manifest files are `moon.mod` / `moon.pkg`; the JSON forms are rejected.
- `try?` was removed from the language, so error propagation is `try ... catch`.

## Ecosystem compatibility

Shanhai deliberately has no third-party dependencies, which removes the usual
"which version of what" problem. The cost is that features the ecosystem
provides elsewhere (templates, auth, ORM) must be built here, and the roadmap
sequences them.

If you are building a package that depends on Shanhai:

- For mooncakes.io, use the published module and registry version in your
  dependency manifest (for example, `lztxwd6666/shanhai-web@0.4.0`). The
  source-line version is not a registry dependency selector.
- Treat `web` as moving; pin exactly if you need stability.
- The `http` types are the safest public contract to build on.
