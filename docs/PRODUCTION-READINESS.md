# Production readiness and release gates

Linux is the only officially supported OS for native deployments. Use this
checklist for the **specific** Linux environment, protocols, and adapters you
intend to deploy. A clean local test suite is a baseline. A job that skips a
native library or a backing service has not verified that feature.

## Build and compatibility

On Linux, start from a clean checkout with the same MoonBit toolchain used for
deployment. The Wasm check and tests cover selected libraries only. The
[linear-Wasm App probe](../scripts/wasm_http_host/app/README.md)
exchanges real HTTP requests through a Python-owned loopback listener with a
network-denied guest. It is serial and buffered, not a guest socket server,
production HTTP adapter, or Wasm-GC async dispatch.

```sh
moon version --all
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test --target native
moon test --target native --release
moon test --target wasm
python3 scripts/ci/contract_gate.py
moon fmt
git diff --exit-code
```

Run [in-process application tests](TESTING.md) for the routes and middleware you ship.
Typecheck the [documentation examples](../examples/doc_snippets) and the examples
you ship. This matrix supplements the [compatibility policy](COMPATIBILITY.md),
[protocol notes](PROTOCOL.md), and [.github/workflows/ci.yml](../.github/workflows/ci.yml).
Record the commit, runner and toolchain version, and any skipped jobs in the release
record.

## Choose the shipped integration

These choices change what you can validate and deploy. They do not enable a
new mode on the default client or infer a deployment policy.

| Need | Shipped boundary |
| --- | --- |
| Direct outbound HTTP | [`Client::send`](../client/README.mbt.md#default-https-protocol-selection) uses HTTP/1.1 for plain HTTP. Eligible native HTTPS requests to DNS hostnames with verified TLS can negotiate HTTP/2 or HTTP/1.1 using ALPN. Persistent HTTP/1.1 connections may be pooled. See the [transport boundaries](COMPATIBILITY.md#client-transport-boundaries) for the legacy and explicit one-shot paths. |
| Direct pooled HTTP/2 | [Eligible direct HTTPS/2 requests](../client/README.mbt.md#default-http2-multiplexing-streaming-upload-and-proxy-auth) multiplex on one verified session per origin and trust key, subject to request-shape, pool and cookie limits. On GOAWAY, accepted streams can finish while new work uses a replacement. Eligible GET/HEAD without explicit bearer may retry once on a closed/GOAWAY failure; a POST is not retried after a send attempt. |
| Cleartext HTTP/2 client | [`http2_cleartext`](../integrations/http2_cleartext/README.mbt.md) opens one explicitly selected numeric TCP peer for a prior-knowledge GET or HEAD. The origin, not the peer, supplies the HTTP authority. No TLS ALPN, HTTP/1 upgrade, DNS, multiplexing, retry, fallback, or reuse. |
| Configured default-client proxy | Explicit [HTTPS CONNECT](../client/README.mbt.md#configure-http-connect-on-the-default-client) supports eligible verified GET/HEAD, bodyless OPTIONS/DELETE, empty POST and bounded buffered POST/PUT/PATCH through a private tunnel; [plain HTTP forwarding](../client/README.mbt.md#configure-plain-http-forwarding-on-the-default-client) supports bounded GET/HEAD/POST on a trusted network. Basic proxy credentials are scoped to the proxy. Neither mode automatically pools, retries or falls back to a direct connection. |
| Plain HTTP forward proxy helpers | [`http_forward`](../integrations/http_forward/README.mbt.md) sends one GET or HEAD through the selected proxy, not directly to the origin. Use the caller-owned transport or the explicit numeric TCP connector. Delivery is bodyless or fixed-length only; no HTTPS tunneling, discovery, fallback, or pooling. |
| Owned WebSocket client | [Experimental native `ws.ClientSession`](../ws/README.mbt.md#owned-websocket-client) owns direct trusted plaintext or verified WSS, with bounded message fragmentation and Ping/Pong/Close. It is single-owner without automatic reconnect or background keepalive; the frozen lower-level 1.x helper promise is unchanged. |
| Reconnecting SSE client | [`Client::subscribe_sse`](../client/README.mbt.md#bounded-reconnecting-subscription) reopens the same direct URL only after a clean 200 (including an idle response), with bounded count, bytes, delay and deadline. It resumes using the completed event ID, stops on 204 and does not retry transport/protocol failures. The one-response helpers remain separate. |
| Authentication and authorization | [`middleware`](../middleware/pkg.generated.mbti) has callback-backed Basic and synchronous/asynchronous bearer authentication, explicit identity and role policies, and composition of required identity policies. Built-in `jwt_hs256` verifies only HS256 tokens with explicit claims policy; applications own secret management, identity membership and other verifiers. JWKS/RS256, OIDC discovery and OAuth flows are not built in. |
| OpenAPI contract | [`openapi`](../openapi/pkg.generated.mbti) emits OpenAPI 3.0.3 for explicitly selected named GET/HEAD/POST/PUT/PATCH/DELETE and named OPTIONS with static and single-segment captures. Explicit query/header, request and response contracts can share validation metadata; decoded path schemas distinguish ordinary and constrained captures. Handler inference and automatic enforcement are not provided. |
| MySQL/MariaDB parameters | [`db/mysql`](../db/mysql/README.mbt.md) performs typed client-side encoding and decoding over the text protocol, including preserving raw bytes in results. `prepare_parameter_count` inspects trusted SQL through MariaDB Connector/C; it prepares and closes a statement without binding or executing it. Server-side bound execution and binary-protocol results are not available; the driver is synchronous, and the migration execution runner is unsupported in 1.x. |

## Package acceptance matrix

| Packages | Evidence required for the configuration you ship |
| --- | --- |
| `http`, `router`, `web`, `server` | Native and applicable wasm tests; real listener returns expected status and headers for supported HTTP versions; request/response streaming, bounded bodies, and graceful shutdown on the deployment topology. |
| `http2`, `server/tls`, `server/tls_tests` | HTTP/2 with an independent client and TLS ALPN; record the OpenSSL version. Test certificate selection, orderly TLS disconnect, certificate rotation, and mTLS if used. |
| `quic` and the server's HTTP/3 adapter | Run the HTTP/3 smoke with libquiche actually loaded and a client reaching the UDP port. A compiled example or a skipped smoke is not a live pass. |
| `ws`, `ws/e2e_tests`, `sse` | Verify negotiation, echo and Close with an independent WebSocket peer. If the experimental owned client is used, distinguish a validated peer Close from a transport abort. Check SSE resume after clean completion and terminal 204, no implicit retry on failure, idle timeouts, and buffering through the production reverse proxy. |
| `client`, `integrations` | Exercise the exact outbound mode and peer you deploy, with bounded timeouts. For direct HTTPS, check certificate verification and the negotiated protocol; a successful HTTP/1.1 or cleartext HTTP/2 request does not verify HTTP/2 over TLS. Check retry and reuse for the selected mode, and verify no fallback or reuse for the one-shot modes. For direct pooled H2, [verify GOAWAY drain](../client/README.mbt.md#default-http2-multiplexing-streaming-upload-and-proxy-auth) with an accepted POST still running while new work uses a fresh session. |
| `db`, `db/postgres`, `db/mysql` | Run the database-driver CI against live engines. Confirm migrations, backup/restore, cancellation and available connection limits under application load. SQLite and MySQL driver calls block the calling thread; bounded pools do not make them asynchronous. PostgreSQL uses an asynchronous wire driver. Do not assume a synchronous external database or SQLite fits a high-concurrency request path. |
| `redis`, `cache` | Test expiry, capacity and recovery with an actual Redis service when used. Verify cache namespace and TTL settings; treat the in-process cache as per worker, not shared. |
| `files`, `resource`, `storage` | Verify static range and conditional responses, file access and mount boundaries, and the real storage backend's write/read/delete cycle with a dedicated test prefix. Do not use production object keys for the smoke. |
| `middleware`, `observe` | Exercise auth policy, cookie flags, proxy/cache variation, and metric and trace delivery. Confirm logs redact application credentials and avoid customer payloads. |
| `i18n`, `template`, `validation`, `util`, `util/deflate` | Check the applicable native and wasm packages, the app's locale fallback and error responses, and escaping at each output context. Verify the native compression library where deployed. |

## Do not substitute a skip for release evidence

- Set up the real database you ship and opt into the named live tests described
  in each driver guide. The PostgreSQL and MySQL/MariaDB suites fail a
  configured connection that cannot be opened. An unconfigured provider is
  not a verification result. Use a disposable test database or isolated
  fixtures.
- SQLite, PostgreSQL and MySQL/MariaDB share typed table declarations and
  filters. A page query and a separate count are not one snapshot by default.
  Run migration and restore exercises with the production deployment's
  concurrency model.
- Validate the actual storage vendor, native TLS/QUIC libraries, and deployment
  platform. A local RustFS, MariaDB or SQLite smoke does not certify a different
  engine, topology or managed service.

## Application deploy checklist

For examples on Linux, see [Run the Tasks starter under systemd](DEPLOY-LINUX.md)
or [Run it in a Linux container](DEPLOY-CONTAINER.md).

1. **Bind and terminate TLS deliberately.** Bind only where your platform expects
   traffic, either behind a reverse proxy or with your configured TLS listener.
   Explicitly decide which proxy may supply forwarding headers; a socket peer address
   and a forwarded user address are different data. Configure
   `@middleware.trusted_proxy` with explicit peer addresses/CIDRs and use
   `Request::client_addr()` only for that trust boundary; never key on raw
   forwarding headers.
2. **Set resource limits.** Choose a connection cap, header/body/idle deadlines, route
   body limits, and an upstream timeout budget using representative traffic. Configure
   proxy timeouts and buffering to suit uploads, downloads, WebSockets, and SSE.
   Generated Tasks and minimal services can use an explicit nonsecret
   [listener profile](../server/README.mbt.md#load-nonsecret-listener-settings)
   via `--config PATH` at startup; environment overrides apply after validation.
   For packaged Tasks, pass the same explicit profile to the launcher preflight
   and startup, as shown in the Linux and container guides.
   No profile is automatically discovered or watched; restart to apply changes.
3. **Make rollout reversible.** Pass readiness before routing traffic, remove the
   instance from rotation before termination, and allow time for requests to drain.
   Test the actual platform's shutdown signal with request traffic in flight.
4. **Exercise dependencies and observe the result.** Validate databases, cache, and
   storage from the configured service identity. Verify the application's logs,
   error rate, latency, and traces before promoting a canary. Exercise a restore
   and rollback before the first release to the target.
5. **Set target-specific SLOs.** Record throughput, p95/p99 latency, error rate, and
   memory for a representative mix of requests. Package tests and a dispatch
   microbenchmark do not establish capacity or determine the best deployment topology.

Enable only the protocols and adapters for which there is live evidence. For
example, a deployment can use HTTP/1.1 and HTTP/2 while keeping HTTP/3 disabled if its
QUIC provider and UDP path have not been verified.
