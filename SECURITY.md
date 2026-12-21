# Security policy

See the [security defaults and negative-regression matrix](docs/SECURITY-MATRIX.md) for shipped defaults, audit disposition, and pinned tests.

## Reporting a vulnerability

Do not open a public issue for a security problem. Report it privately (GitHub
security advisory, or email the maintainers if an advisory is unavailable) with:

- the affected package and version,
- a minimal reproduction (a byte sequence, a config, or a short program),
- the impact you believe it has.

You will get an acknowledgement, and a fix plus a `CHANGELOG` entry with the
version that carries it. Credit is given unless you ask otherwise.

## Scope

In scope: the HTTP/1.1 parser and encoder, the server driver, the TLS binding,
static-file resolution, the WebSocket frame codec and handshake, and session
cookie signing.

Out of scope: the example applications; anything that requires modifying the
deployment or the host.

## Designing around this framework

Things a user of Shanhai must still get right themselves, and which a review
should check:

- **TLS certificates** are provided by you and loaded at startup; the framework
  refuses a key that does not match the leaf, but it will not renew anything.
- **Session secrets** must be at least 16 random bytes; the framework will not
  generate one for you and will not warn about a weak one.
- **Rate limiting** and **authentication** remain application policies:
  Shanhai ships `rate_limit(decide=...)`, bounded in-process token buckets,
  `redis_rate_limit`/`redis_rate_limit_identity` (fixed window with explicit
  fail-open/fail-closed), `bearer` / `bearer_async`, `basic_auth`, `jwt_hs256`
  (HS256 only), and identity role/policy layers. The application still chooses
  keys, trust boundaries, credentials, clocks, and backend policy; do not key
  on unverified proxy headers. For a reverse proxy, configure
  `@middleware.trusted_proxy` with explicit socket-peer addresses/CIDRs: it
  parses `Forwarded`/`X-Forwarded-For` only when the socket peer is trusted,
  `Request::client_addr()` otherwise falls back to `peer_addr()`, and
  `peer_addr()` keeps its original meaning. JWKS/RS256, OIDC discovery, and
  OAuth2 flows are out of scope for 1.x built-ins; use the
  verifier/authenticator callback boundary or an external identity gateway
  (non-HS256 `alg` is rejected).
- **Request bodies** are capped; JSON decoding defaults to 2 MiB with an
  explicit per-route `json_limit=` that is always bounded by the route/server
  body cap, and multipart has its own part/total limits, so raise them
  deliberately.
