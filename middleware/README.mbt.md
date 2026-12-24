# shanhai/middleware

The middleware a service needs on day one.

| Middleware | Purpose |
|---|---|
| `logger` | one access log line, text or JSON (`LoggerConfig::json()`) |
| `cors` | preflight, allow-origin, credentials, `Vary` |
| `compress` | `Accept-Encoding` negotiation and gzip |
| `session` | signed session cookies (state on the client) |
| `session_store` | server-side sessions over any `cache.Cache` (state on the server) |
| `security_headers` | CSP, HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy` |
| `csrf` | double-submit CSRF token |
| `bearer` | bearer-token authentication into `req.extensions()` |
| `timeout` | cooperative per-handler deadline (`timeout(ms, status=504) -> Layer?`) |
| `trusted_proxy` | explicit socket-peer trust for `Forwarded` / `X-Forwarded-*` and `client_addr()` |

```moonbit nocheck
///|
let app = app
  .wrap(logger(config=LoggerConfig::default().json()))
  .wrap(security_headers())
  .wrap(csrf())
  .wrap(cors(config=CorsConfig::permissive()))
  .wrap(compress())
  .wrap(session(config=SessionConfig::new(secret~)))
```

Wrap order is outermost-first: the first `wrap` is the layer a request enters
first.

## Timeouts

`timeout(ms, status=504)` returns a `Layer?`. Positive `ms` and an error status
(400–599) are required; invalid values return `None`. The layer wraps the inner
middleware and handler until they return a `Response`; it cancels the handler
cooperatively on deadline and returns the configured status with the safe body
`request timed out`. A handler that observes cancellation through
`@async.handle_cancellation` and returns late still gets the timeout response
because the deadline wins. A streaming body produced after the handler returns
is outside this deadline.

## Trusted proxies

`trusted_proxy(config=TrustedProxyConfig::new(proxies=[...]))` returns a
`Layer?` (`None` for any invalid IP/CIDR; an empty list trusts nobody). Only a
socket peer matching the configured IPv4/IPv6 addresses or CIDRs may supply
`Forwarded` (RFC 7239, preferred) or `X-Forwarded-For`; an untrusted peer's
headers are ignored, so direct clients cannot spoof a client address. The chain
is read right to left, skipping trusted proxies, and the first untrusted hop is
stored for `Request::client_addr()`. Without a trusted peer or a valid header,
`client_addr()` falls back to `Request::peer_addr()`; `peer_addr()` itself is
never changed. Header length and hop count are bounded, and malformed or
overlong headers are ignored. `forwarded_proto(true)` / `forwarded_host(true)`
are explicit opt-ins for `Request::client_proto()` / `Request::client_host()`;
`host` is normalized by `@http.normalize_host`.

For one in-process bucket per client **IP**, use `rate_limit_client_ip`.
Install any trusted proxy layer first:

```moonbit nocheck
///|
fn reports(store : TokenBucketStore, now : () -> UInt64) -> @web.App? {
  guard trusted_proxy(config=TrustedProxyConfig::new(proxies=["10.0.0.0/8"]))
    is Some(proxy) else {
    return None
  }
  Some(
    @web.App::new()
    .wrap(proxy)
    .wrap(rate_limit_client_ip(store~, now~))
    .try_get("/report", _ => @web.Response::text("ok")),
  )
}
```

The IP policy uses only the resolved numeric address. Direct connections
from the same IP share a bucket regardless of their ports; equivalent IPv6
spellings share one bucket. IPv4 and IPv6 (including IPv4-mapped IPv6) remain
separate families. Clients behind one NAT may share a quota: use
`rate_limit_identity` for an account quota instead. An absent or nonnumeric
address returns 403 without reading the clock or allocating a bucket.
An empty bucket returns 429; a full store returns 503 for a new IP.
Use a dedicated store per policy and the same refill tick units as
`rate_limit_store`. Neither limiter infers Retry-After from those units.

`Request::client_addr()` still falls back to the complete socket peer,
including its port; `Request::peer_addr()` remains unchanged. No forwarding
headers are used unless an explicitly trusted proxy layer resolved them.
Keep `rate_limit_store(key=..., ...)` for application-defined keys.

## Authentication and authorization

For a complete [private report example](../docs/AUTHENTICATION.md), combine an
application-owned bearer verifier, a route-group role policy, and escaped
HTML that isn't cached. Its in-process tests distinguish 401, 403, and 503.

`jwt_hs256(secret~, issuer?, audience?, leeway_s~, now~, key~, claim~)`
verifies HS256 tokens minted elsewhere: only `alg="HS256"` is accepted and
`crit` headers are rejected. A configured issuer must match the `iss` string;
a configured audience must match `aud` or a string in its array. The optional `exp`, `nbf`, and `iat` claims use Unix seconds,
including fractions; see the [exact time boundaries](../docs/AUTHENTICATION.md#stateless-hs256-bearer-tokens).
A nonempty string from `claim` (default `sub`) is stored in the request
extension named by `key` (default `identity`). Missing or invalid tokens get
401 with a Bearer challenge. A negative leeway or an empty secret, key,
claim, issuer or audience returns `None` at configuration time. Other algorithms, JWKS/RS256, OIDC discovery, and OAuth2
flows are out of scope for 1.x built-ins: keep HS256 verification here, or
supply an application-owned verifier callback/authenticator or an external
identity gateway. Non-HS256 `alg` values are rejected by a regression test.

## Sessions

Two backends share one contract: a handler reads the payload from
`SESSION_KEY`, and writes `SESSION_NEW_KEY` to replace the session.

| Backend | Where the state lives | Write behaviour |
|---|---|---|
| `session` | client, in a signed cookie | the cookie is re-signed |
| `session_store` | server, keyed by an opaque id in the cookie | the id rotates on every write |

The signed cookie is **signed, not encrypted**: the payload is visible to the
client, so store only an identifier or non-sensitive state. The store keeps
the payload server-side and is the backend to use when the session must be
revocable.

`SessionStoreConfig::ttl(seconds)` sets the lifetime and accepts only a
positive value; `None` comes back for zero or negative. A cache reads
`ttl_s <= 0` as "never expires" while a browser reads `Max-Age <= 0` as
"delete now", so a non-positive lifetime would leave a record nothing can
reclaim. The cookie's `Max-Age` is derived through the same check.

```moonbit nocheck
///|
let config = @middleware.SessionStoreConfig::default().ttl(3600L).unwrap_or(
  @middleware.SessionStoreConfig::default(),
)
app.wrap(@middleware.session_store(cache, config=config))
```

`SESSION_ID_KEY` names the session a request was loaded under: it is set by
`session_store` only, and only when the cookie carried a well-formed id that
resolved to a live record. The signed `session` backend never sets it. It is
**load-time identity, stale after a write** — a handler that also writes
`SESSION_NEW_KEY` rotates the id and deletes the record this key points to,
so never use it to index the session the same request wrote. It is a
bearer-equivalent credential: **never log it**, never serialize it. Per-user
session lists belong to the application, keyed by an application login id
kept inside the opaque payload (it survives the rotation).

`revoke_session(cache, sid)` deletes a session record, so the id stops
resolving on the next request. The id must have the shape the middleware
mints; anything else is ignored. Revocation is **best effort** and only as
reliable as the cache behind it: an in-process LRU revokes only within its
process, so a multi-process deployment needs a shared backend such as Redis.
Idle timeouts and per-user session lists are the application's state, not the
framework's.

The logout recipe is the two public calls plus a clearing cookie:

```moonbit nocheck
///|
match req.extensions().get(@middleware.SESSION_ID_KEY) {
  Some(sid) => @middleware.revoke_session(cache, sid)
  None => ()
}
```

followed by a `Set-Cookie` with `Max-Age=0` built from the same cookie name
and `Secure` attribute as the store config. Do not also set
`SESSION_NEW_KEY` in a logout response: the middleware appends its own live
cookie after the handler's, and the browser would keep the live one.

## Notes

- **Cache variation.** CORS adds `Origin` to `Vary` even when the request has
  no `Origin`. It advertises credentials only for an allowed origin. A preflight
  needs both `Origin` and `Access-Control-Request-Method` on an OPTIONS request.
  If a handler or inner layer already emitted the same single origin or
  credential grant, the outer CORS policy leaves it alone. The
  [Fetch grammar](https://fetch.spec.whatwg.org/#http-new-header-syntax)
  allows one value for each of these fields, not a comma-separated list.
  This does not reconcile conflicting policies; configure one policy or
  reuse the same one in the application and its route group.
  Compression adds `Accept-Encoding` without dropping language, origin or
  application-specific fields. Both layers preserve `Vary: *`.

- **Compression.** All `Accept-Encoding` fields participate. Coding names are
  case-insensitive, an explicit `gzip` or `x-gzip` overrides `*`, and a higher
  explicit weight for `identity` selects the original body. A zero or malformed
  gzip weight rules out gzip. If nothing matches the layer retains the
  original response rather than emitting 406. It skips partial, encoded,
  signed, digested, streaming and `no-transform` responses. Quoted text in
  another `Cache-Control` directive's value does not count as `no-transform`.
  Gzip weakens a strong ETag because it changes the representation bytes.
  For conditional GET/HEAD with compression, register a route-scoped
  revalidation layer before compression so it compares the selected response
  after encoding. A handler that already returned 304 leaves no representation
  for compression to select. See the [verified middleware example](../examples/middleware/README.md).
- **Logger.** Text and JSON formats escape line breaks; elapsed time uses the
  runtime's elapsed-time clock. The size is the buffered or declared
  representation length, not a socket byte count. Unknown sizes are omitted.
  Call `LoggerConfig::default().without_response_size()` to omit known sizes
  as well. It works in both text and JSON logs without changing the response.
  Raw 5xx details are omitted by default. Only use `with_error_details()`
  when internal errors have been sanitized for your log destination.
  `logger_with_emit` takes a synchronous, non-blocking line callback. The
  layer is dispatch-only: early pre-dispatch 400/408/413/417/431 responses are
  not seen. For wire-level logging, `logger_observer(config~, emit~)` returns a
  `RequestObserver` for `server.Config::request_observer` that also logs those
  early outcomes; they carry no request id, response size, or 5xx error detail
  because no `Request` or middleware ran.
- **Trace context (opt-in).** Use `logger_with_trace_context()` and wrap
  `observe.tracing(...)` first, outside the logger. This appends `trace_id`
  and `span_id` in text or JSON when validated context is already present
  at logger entry. The logger does not use raw request trace headers.
  See [request correlation interop](../observe/README.mbt.md#correlating-the-access-log-span-and-route-counter)
  for the independent live log/trace/metrics check.
  If tracing cannot create a local span, the active context can be a
  validated parent instead. The default logger output is unchanged.
- **Request ids.** Wrap with `request_id()` before the logger. The selected id
  goes into request extensions and a single response `X-Request-Id` field.
  Incoming ids are ignored unless `trust_incoming=true` is enabled behind a
  trusted proxy that overwrites the header. This id is for correlation, not
  authentication or authorization.
- **Security headers** default to the strict values; `SecurityHeaders::plaintext()`
  omits HSTS for a service behind a TLS terminator.
- **CSRF** reads the token from a header only. A form field would mean reading
  the body before the check, and every modern client can set a header.
- **Bearer** verifies the token and writes an identity into the request
  extensions; authorization policy is the application's decision.

## Rate-limit composition

`rate_limit(decide=...)` turns an application policy into admission or a 429
response. It doesn't select an identity, key or clock. For example, the
in-process fixture `middleware/rate_limit_composition_test.mbt` gives one
app a shared `TokenBucket`: it captures a caller-controlled clock in whole
seconds, saves the state returned by `take`, and computes an optional
`Retry-After` as the predicted tick minus the current tick after rejection.
A delay that cannot be represented is omitted, not truncated. If your clock
uses finer ticks, convert the remaining duration to seconds and round up.

This fixture represents one endpoint-wide quota, not a per-client or
distributed limiter. If you adopt a per-client quota, select a stable key
from an authenticated identity or an explicitly trusted transport source,
not from an unverified forwarded header. `trusted_proxy` can resolve
`Request::client_addr()` for an explicitly configured proxy chain. The application owns synchronization
wherever it shares mutable state across concurrent execution contexts.

A bounded `TokenBucketStore` does not evict entries automatically. To free
slots without resetting a partially used quota, call `reclaim_full(now=...)`
from application-owned maintenance. It scans the bounded store and removes
only entries that are fully refilled at the supplied tick. A re-created
bucket starts a new refill schedule; use the same clock and synchronization
as admission.

For a real HTTP/1.1 smoke check, run
`moon run server/rate_limit_interop --target native --frozen --deny-warn`
with Python 3 installed. A private loopback listener accepts one request and
rejects the second, on a separate TCP connection, with 429 and
`Retry-After: 10`. The fixture uses a fixed tick for repeatability. It checks
the endpoint quota and response headers. A separate two-token IP policy admits
both connections; after the server task stops, deterministic refill and
reclamation verify that the two requests used one IP bucket, not two. This
does not test multi-instance coordination.

The [private report walkthrough](../docs/AUTHENTICATION.md#share-a-reader-quota-across-report-views)
shows identity-keyed admission after role authorization across two report
views, with an independent live loopback check and deterministic refill.
An optional application-owned `cost` on `rate_limit_identity` can charge
different positive token counts against one in-process identity bucket.
The default is one token. A request is charged the whole cost or nothing;
zero or above-capacity costs return `503` without allocating or spending a
bucket. This option does not change Redis policies.

For a shared limiter across processes, `redis_rate_limit(pool~, limit~,
window_ms~, key~, ...)` and `redis_rate_limit_identity(...)` use a fixed
window stored in Redis. The EVAL script atomically increments the key, sets
the expiry on first admission, and returns the remaining PTTL on denial; the
layer replies 429 with a whole-second `Retry-After` rounded up. A missing
identity returns 403 without contacting Redis. The default backend failure
mode rejects with 503; pass `failure=Allow` to fail open. Give each distinct
limit its own `prefix`, since keys are prefixed verbatim. Configuration with a
nonpositive limit/window or an empty prefix returns `None`. Live verification
runs when `SHANHAI_REDIS_PORT` points at a disposable Redis server, or at
127.0.0.1:6379 when reachable; an explicitly configured port must connect.
Those live tests cover allow then reject in one fixed window, the per-key TTL
and reset after expiry, distinct key and identity counters, and a real Redis
error reply (a wrong-type key) under both `Reject` and `Allow`.


The gzip layer omits `Accept-Ranges` from a 200 it newly compresses.
[Byte offsets refer to the encoded representation](https://www.rfc-editor.org/rfc/rfc9110.html#section-14.1.2),
not the original body. Identity and pre-encoded responses, and existing
206/Content-Range responses, retain their original range metadata.
