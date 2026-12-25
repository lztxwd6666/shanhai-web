# Production readiness and release gates

Linux is the only officially supported OS for native deployments. Use this
checklist for the exact Linux environment, protocols and adapters you plan to
deploy. A clean local test suite is only the baseline; a job that skips a
native library or backing service has not verified that feature.

## Build and compatibility

Start from a clean checkout on Linux with the same MoonBit toolchain you will
deploy. The Wasm checks and tests cover selected libraries only. The
[linear-Wasm App probe](../scripts/wasm_http_host/app/README.md) sends real HTTP
requests through a Python-owned loopback listener to a guest with no network
access. It is serial and buffered; it is not a guest socket server, a
production HTTP adapter or Wasm-GC async dispatch.

```sh
moon version --all
moon fmt --check
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon check examples/doc_snippets --target native --deny-warn
moon test --target native
moon test --target native --release
moon test --target wasm
python3 scripts/ci/contract_gate.py
python3 scripts/ci/release_check.py
```

Run [in-process application tests](TESTING.md) for the routes and middleware
you ship, and typecheck the documentation examples and your own examples. This
checklist supplements the [compatibility policy](COMPATIBILITY.md),
[protocol notes](PROTOCOL.md) and
[.github/workflows/ci.yml](../.github/workflows/ci.yml). Record the commit,
runner, toolchain version and any skipped jobs in the release record.

## Choose the shipped integration

These options change what you can validate and deploy. They do not enable a new
mode on the default client or choose a deployment policy for you.

| Need | Shipped boundary |
| --- | --- |
| Direct outbound HTTP | [`Client::send`](../client/README.mbt.md#default-https-protocol-selection) uses HTTP/1.1 for plain HTTP. Eligible native HTTPS requests to DNS hostnames with verified TLS negotiate HTTP/2 or HTTP/1.1 through ALPN. Persistent HTTP/1.1 connections can be pooled. See [transport boundaries](COMPATIBILITY.md#client-transport-boundaries) for legacy and explicit one-shot paths. |
| Direct pooled HTTP/2 | [Eligible direct HTTPS/2 requests](../client/README.mbt.md#default-http2-multiplexing-streaming-upload-and-proxy-auth) share one verified session per origin and trust key, within request-shape, pool and cookie limits. On GOAWAY, accepted streams can finish while new work uses a replacement. Eligible GET/HEAD without an explicit bearer may retry once after a closed/GOAWAY failure; POST is not retried after a send attempt. |
| Cleartext HTTP/2 client | [`http2_cleartext`](../integrations/http2_cleartext/README.mbt.md) opens one explicitly selected numeric TCP peer for a prior-knowledge GET or HEAD. The origin, not the peer, supplies the HTTP authority. There is no TLS ALPN, HTTP/1 upgrade, DNS, multiplexing, retry, fallback or reuse. |
| Configured default-client proxy | Explicit [HTTPS CONNECT](../client/README.mbt.md#configure-http-connect-on-the-default-client) supports eligible verified GET/HEAD, bodyless OPTIONS/DELETE, empty POST and bounded buffered POST/PUT/PATCH through a private tunnel. [Plain HTTP forwarding](../client/README.mbt.md#configure-plain-http-forwarding-on-the-default-client) supports bounded GET/HEAD/POST on a trusted network. Basic proxy credentials are scoped to the proxy. Neither mode pools automatically, retries or falls back to a direct connection. |
| Plain HTTP forward proxy helpers | [`http_forward`](../integrations/http_forward/README.mbt.md) sends one GET or HEAD through the selected proxy, not directly to the origin. Use the caller-owned transport or explicit numeric TCP connector. Delivery is bodyless or fixed-length only; there is no HTTPS tunneling, discovery, fallback or pooling. |
| Owned WebSocket client | The experimental native [`ws.ClientSession`](../ws/README.mbt.md#owned-websocket-client) owns a direct trusted plaintext or verified WSS connection, with bounded message fragmentation and Ping/Pong/Close. It has a single owner, no automatic reconnect and no background keepalive. The frozen lower-level 1.x helper promise is unchanged. |
| Reconnecting SSE client | [`Client::subscribe_sse`](../client/README.mbt.md#bounded-reconnecting-subscription) reopens the same direct URL only after a clean 200, including an idle response, with bounded count, bytes, delay and deadline. It resumes from the completed event ID, stops on 204 and does not retry transport or protocol failures. The one-response helpers remain separate. |
| Authentication and authorization | [`middleware`](../middleware/pkg.generated.mbti) has callback-backed Basic and synchronous/asynchronous bearer authentication, explicit identity and role policies, and composition of required identity policies. Built-in `jwt_hs256` verifies only HS256 tokens with an explicit claims policy; the application manages secrets, identity membership and other verifiers. JWKS/RS256, OIDC discovery and OAuth flows are not built in. |
| OpenAPI contract | [`openapi`](../openapi/pkg.generated.mbti) emits OpenAPI 3.0.3 for explicitly selected named GET/HEAD/POST/PUT/PATCH/DELETE and named OPTIONS with static paths and single-segment captures. Explicit query, header, request and response contracts can share validation metadata; decoded path schemas distinguish ordinary and constrained captures. There is no handler inference or automatic enforcement. |
| MySQL/MariaDB parameters | [`db/mysql`](../db/mysql/README.mbt.md) encodes and decodes typed values on the client side over the text protocol, including preserving raw bytes in results. `prepare_parameter_count` inspects trusted SQL through MariaDB Connector/C; it prepares and closes a statement without binding or executing it. Server-side bound execution and binary-protocol results are not available. The driver is synchronous, and the migration execution runner is unsupported in 1.x. |

## Package acceptance matrix

| Packages | Evidence required for the configuration you ship |
| --- | --- |
| `http`, `router`, `web`, `server` | Native and applicable Wasm tests; a real listener returns the expected status and headers for each supported HTTP version; request/response streaming, bounded bodies and graceful shutdown on the deployment topology. |
| `http2`, `server/tls`, `server/tls_tests` | HTTP/2 with an independent client and TLS ALPN; record the OpenSSL version. Test certificate selection, orderly TLS disconnect, certificate rotation and mTLS if used. |
| `quic` and the server's HTTP/3 adapter | Run the HTTP/3 smoke with `libquiche` actually loaded and a client reaching the UDP port. A compiled example or a skipped smoke is not a live pass. |
| `ws`, `ws/e2e_tests`, `sse` | Verify negotiation, echo and Close with an independent WebSocket peer. If the experimental owned client is used, distinguish a validated peer Close from a transport abort. For SSE, check resume after clean completion, terminal 204, no implicit retry on failure, idle timeouts and buffering through the production reverse proxy. |
| `client`, `integrations` | Exercise the exact outbound mode and peer you deploy, with bounded timeouts. For direct HTTPS, check certificate verification and the negotiated protocol; a successful HTTP/1.1 or cleartext HTTP/2 request does not verify HTTP/2 over TLS. Check retry and reuse for the selected mode, and confirm no fallback or reuse for one-shot modes. For direct pooled H2, [verify GOAWAY drain](../client/README.mbt.md#default-http2-multiplexing-streaming-upload-and-proxy-auth) with an accepted POST still running while new work uses a fresh session. |
| `db`, `db/postgres`, `db/mysql` | Run the database-driver CI against live engines. Confirm migrations, backup/restore, cancellation and connection limits under application load. SQLite and MySQL driver calls block the calling thread; bounded pools do not make them asynchronous. PostgreSQL uses an asynchronous wire driver. Do not assume a synchronous external database or SQLite fits a high-concurrency request path. |
| `redis`, `cache` | Test expiry, capacity and recovery against a real Redis service when used. Check cache namespace and TTL settings. Treat the in-process cache as per worker, not shared. |
| `files`, `resource`, `storage` | Verify static range and conditional responses, file access and mount boundaries, and a real storage backend's write/read/delete cycle with a dedicated test prefix. Do not use production object keys for the smoke test. |
| `middleware`, `observe` | Exercise auth policy, cookie flags, proxy/cache variation, and metric and trace delivery. Confirm logs redact application credentials and do not contain customer payloads. |
| `i18n`, `template`, `validation`, `util`, `util/deflate`, `db/schema_codegen` | Check the applicable native and Wasm packages, the app's locale fallback and error responses, and escaping at each output context. Verify the native compression library where deployed. |

## Do not substitute a skip for release evidence

- Set up the real database you ship and opt into the named live tests described
  in each driver guide. The PostgreSQL and MySQL/MariaDB suites fail when a
  configured connection cannot be opened. An unconfigured provider is not a
  verification result. Use a disposable test database or isolated fixtures.
- SQLite, PostgreSQL and MySQL/MariaDB share typed table declarations and
  filters. A page query and a separate count are not one snapshot by default.
  Run migration and restore exercises with the concurrency model used in
  production.
- Validate the actual storage vendor, native TLS/QUIC libraries and deployment
  platform. A local RustFS, MariaDB or SQLite smoke test does not certify a
  different engine, topology or managed service.

## Application deploy checklist

For Linux examples, see [Run the Tasks starter under systemd](DEPLOY-LINUX.md)
or [Run it in a Linux container](DEPLOY-CONTAINER.md).

1. **Choose where TLS ends.** Bind only where your platform expects traffic:
   behind a reverse proxy or with your configured TLS listener. Decide
   explicitly which proxy may supply forwarding headers; the socket peer
   address and a forwarded client address are different data. Configure
   `@middleware.trusted_proxy` with explicit peer addresses or CIDRs, and use
   `Request::client_addr()` only at that trust boundary. Never trust raw
   forwarding headers.
2. **Set resource limits.** Choose a connection cap, header/body/idle
   deadlines, route body limits and an upstream timeout budget using
   representative traffic. Configure proxy timeouts and buffering for uploads,
   downloads, WebSockets and SSE. Generated Tasks and minimal services can load
   an explicit non-secret
   [listener profile](../server/README.mbt.md#load-nonsecret-listener-settings)
   with `--config PATH` at startup; environment overrides apply after
   validation. For packaged Tasks, pass the same profile to the launcher
   preflight and startup, as shown in the Linux and container guides. Profiles
   are not discovered or watched automatically; restart to apply changes.
3. **Make rollout reversible.** Pass readiness before routing traffic, remove
   the instance from rotation before termination, and leave time for requests
   to drain. Test the platform's shutdown signal with requests in flight.
4. **Exercise dependencies and watch the result.** Validate databases, cache
   and storage from the configured service identity. Check logs, error rate,
   latency and traces before promoting a canary. Exercise a restore and
   rollback before the first release to the target.
5. **Set target-specific SLOs.** Record throughput, p95/p99 latency, error rate
   and memory for a representative request mix. Package tests and a dispatch
   microbenchmark do not establish capacity or pick the best deployment
   topology.

Enable only the protocols and adapters for which you have live evidence. For
example, a deployment can use HTTP/1.1 and HTTP/2 while leaving HTTP/3 disabled
if its QUIC provider and UDP path have not been verified.
