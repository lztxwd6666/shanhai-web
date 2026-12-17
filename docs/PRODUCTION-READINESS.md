# Production readiness and release gates

Linux is the only officially supported OS for native deployments. Use this
checklist for the **specific** Linux environment, protocols, and adapters you
intend to deploy. A clean local test suite is a baseline. A job that skips a
native library or a backing service has not verified that feature.

## Build and compatibility

On Linux, start from a clean checkout with the same MoonBit toolchain used for
deployment. The Wasm check covers selected libraries only; it does not verify
a deployment.

```sh
moon version --all
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test --target native
moon test --target native --release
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

## Package acceptance matrix

| Packages | Evidence required for the configuration you ship |
| --- | --- |
| `http`, `router`, `web`, `server` | Native and applicable wasm tests; real listener returns expected status and headers for supported HTTP versions; request/response streaming, bounded bodies, and graceful shutdown on the deployment topology. |
| `http2`, `server/tls`, `server/tls_tests` | HTTP/2 with an independent client and TLS ALPN; record the OpenSSL version. Test certificate selection, orderly TLS disconnect, certificate rotation, and mTLS if used. |
| `quic` and the server's HTTP/3 adapter | Run the HTTP/3 smoke with libquiche actually loaded and a client reaching the UDP port. A compiled example or a skipped smoke is not a live pass. |
| `ws`, `ws/e2e_tests`, `sse` | Verify WebSocket negotiation and echo with an independent client. Check SSE reconnection, idle timeouts, and buffering through the production reverse proxy. |
| `client`, `integrations` | Exercise real upstream calls using the deployed proxy/TLS configuration. Verify bounded timeouts and that retries and fallback do not duplicate non-idempotent work. |
| `db`, `db/postgres`, `db/mysql` | Run the database-driver CI against live engines. Confirm migrations, backup/restore, cancellation and available connection limits under application load. Pick an external database for concurrent writes rather than assuming SQLite fits the workload. |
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
- PostgreSQL and SQLite expose a shared typed predicate model. A page query
  and a separate count are not one snapshot by default. Run migration and
  restore exercises with the production deployment's concurrency model.
- Validate the actual storage vendor, native TLS/QUIC libraries, and deployment
  platform. A local RustFS, MariaDB or SQLite smoke does not certify a different
  engine, topology or managed service.

## Application deploy checklist

For examples on Linux, see [Run the Tasks starter under systemd](DEPLOY-LINUX.md)
or [Run it in a Linux container](DEPLOY-CONTAINER.md).

1. **Bind and terminate TLS deliberately.** Bind only where your platform expects
   traffic, either behind a reverse proxy or with your configured TLS listener.
   Explicitly decide which proxy may supply forwarding headers; a socket peer address
   and a forwarded user address are different data.
2. **Set resource limits.** Choose a connection cap, header/body/idle deadlines, route
   body limits, and an upstream timeout budget using representative traffic. Configure
   proxy timeouts and buffering to suit uploads, downloads, WebSockets, and SSE.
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
