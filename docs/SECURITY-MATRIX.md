# Security defaults and negative-regression matrix

Status: last audited on 2026-12-21, when the source line was labeled 1.3.0.
This matrix records the shipped defaults, configuration boundaries, expected
safe behavior and the deterministic tests that pin them. It complements
[SECURITY.md](../SECURITY.md), [AUTHENTICATION.md](AUTHENTICATION.md) and
[COMPATIBILITY.md](COMPATIBILITY.md). File references are
repository-relative; line numbers are approximate, and function or test names
are the stable part.

## Defaults and expected behavior

| Domain | Default / configuration | Expected safe behavior | Regression tests |
|---|---|---|---|
| Signed session cookie | `SessionConfig::new` defaults `secure=true`, `http_only=true`, `same_site="Lax"`, `max_age=0` (`middleware/session.mbt:55`). Secret is caller supplied; negative `max_age` is invalid. | HMAC-SHA256 signature over issue/expiry/payload; tamper, payload change, legacy format, far-future issue time, expiry, negative `max_age` (fail closed), and a cookie minted with expiry 0 under a now-positive `max_age` are rejected. Cookie re-issued only when `SESSION_NEW_KEY` is written. | `middleware/session_expiry_test.mbt:14-110`, `middleware/session_lifecycle_test.mbt:57-112`, `middleware/coverage_test.mbt:21-67` |
| Server-side session store | `SessionStoreConfig::default` cookie `shanhai.store`, `ttl_s=3600`, `secure=true`, `http_only=true`, `same_site="Lax"` (`middleware/session_store.mbt:27,138`); `ttl` rejects nonpositive (`:64-87`). | Only valid 32–128 URL-safe ids are used; unknown/malformed ids expose no `SESSION_ID_KEY`; every write rotates to a fresh random id and deletes the previous record; `revoke_session` deletes a live id and ignores malformed ids; cookie name differs from the signed backend. | `middleware/session_store_gap_test.mbt:24-61`, `middleware/session_id_test.mbt:35-93`, `middleware/session_revoke_test.mbt:30-72`, `middleware/session_store_ttl_test.mbt:64-107`, `middleware/session_names_test.mbt:7-19` |
| CSRF double-submit | `CsrfConfig::default` cookie `shanhai.csrf`, header `X-CSRF-Token`, `same_site="Strict"`, `secure=true` (`middleware/csrf.mbt:29-30`). | GET/HEAD/OPTIONS/TRACE are exempt and issue a token when absent; POST/PUT/PATCH/DELETE require a matching non-empty cookie/header pair; mismatches are 403 with fixed body; duplicate cookies use the first value consistently with session. | `middleware/csrf.mbt:107-164`, `middleware/csrf_cookie_order_test.mbt:10-31`, `middleware/security_matrix_test.mbt:99` |
| CORS | `CorsConfig::permissive()` is `["*"]` without credentials; `none()` grants nothing; explicit `allow_origin` matches exactly; `credentials` off by default (`middleware/cors.mbt`). | Every response carries `Vary: Origin`; wildcard with credentials grants no origin; explicit allowed origin is echoed with credentials; non-listed origin gets no grant; preflight returns 204 only with configured methods/headers. | `middleware/cors.mbt:128-148`, `middleware/cors_gap_test.mbt:31-56`, `middleware/coverage_test.mbt:122` |
| Security headers | `SecurityHeaders::default` sends strict CSP, HSTS, `nosniff`, `DENY`, conservative referrer policy, and camera/mic/geolocation permissions policy; `plaintext()` omits HSTS (`middleware/security_headers.mbt:28-41`). | All default headers are applied to dispatched responses; plaintext mode omits only HSTS; explicit empty fields disable that header. Pre-dispatch early 400/408/413/417/431 responses bypass middleware and therefore do not carry these headers (documented behavior). | `middleware/security_headers.mbt:85-107`, `middleware/security_matrix_test.mbt:133`, `server/early_headers_test.mbt` |
| Bearer / async Bearer | `BearerConfig::fixed`/`custom` require a token by default (`required=true`, `middleware/auth.mbt:28,39`); async verifier maps to Accepted/Rejected/Unavailable. | Missing/invalid credentials get 401 with `WWW-Authenticate: Bearer`; rejected never stores identity; unavailable gets generic 503 with no identity; scheme matching is case-insensitive; exactly one `Authorization` header is required, duplicates rejected; fixed token comparison is constant-time. | `middleware/auth.mbt`, `middleware/auth_basic_test.mbt`, `middleware/auth_async_test.mbt:2`, `middleware/auth_scheme_test.mbt:2`, `middleware/security_matrix_test.mbt:52` |
| Basic auth | `basic_auth(realm, verify)` rejects empty/non-printable/quote/backslash realms; credentials decoded from single `Authorization` header (`middleware/auth_basic.mbt`). | Missing/duplicate/malformed/non-canonical Base64/control characters fail with 401 and challenge; accepted UTF-8 user+password (colon split at first colon) passed to verifier without logging; only accepted identity stored. | `middleware/auth_basic_test.mbt:2`, `middleware/auth_basic.mbt` |
| JWT HS256 | `jwt_hs256(secret, issuer?, audience?, leeway_s=0, now, key="identity", claim="sub")` returns `None` for empty secret/key/claim/configured issuer/audience or negative leeway (`middleware/jwt.mbt`). | Only exact `alg="HS256"` accepted; `crit` rejected; canonical base64url segments only; HMAC constant-time; `exp`/`nbf`/`iat` finite numeric checks with leeway; issuer/audience (`aud` string or array); non-empty subject claim required; missing/invalid → 401 Bearer challenge with no identity; duplicate Authorization rejected; token bounded to 8192 bytes. | `middleware/jwt_test.mbt:62-103`, `middleware/security_matrix_test.mbt:52` |
| Password hashing | scrypt PHC strings (`$scrypt$n=16384,r=8,p=1$salt$hash`), fresh 16-byte CSPRNG salt, 32-byte digest; RFC 7914; parameter bounds `N<=1048576`, `N*r<=1048576` blocks (128 MiB), `N*r*p<=2097152` work units, `r<=64`, `p<=16` (`util/password.mbt:25-51, util/scrypt.mbt`). | Same password hashes differ; wrong password fails; malformed hash raises typed `PasswordError`, never treats corrupt row as failed login; empty/truncated digests rejected; oversized stored parameters rejected before allocation; `needs_rehash` detects weaker parameters; salt/hash bounds enforced. | `util/password.mbt:164-255`, `util/scrypt_test.mbt:7-62` |
| Rate limiting | `rate_limit_store`/`rate_limit_identity` use bounded `TokenBucketStore`; `redis_rate_limit`/`redis_rate_limit_identity` validate positive limit/window/non-empty prefix and default `failure=Reject` (fail closed), `Allow` opt-in fail open (`middleware/rate_limit_*.mbt`). | Missing identity returns 403 without clock/store/Redis; separate identities/keys isolated; exhaustion 429 with `Retry-After`; backend errors 503 fail-closed or pass through only with explicit `Allow`; trusted-proxy key uses `client_addr()` and spoofed headers cannot affect it. | `middleware/rate_limit_store_test.mbt:2`, `middleware/rate_limit_identity_test.mbt:2`, `middleware/rate_limit_redis_test.mbt:15-248`, `middleware/rate_limit_redis_wbtest.mbt:16-67`, `middleware/trusted_proxy_rate_limit_test.mbt:20` |
| Error and log leakage | `HttpError::Internal` detail never sent on wire; detail stored in `ERROR_DETAIL_KEY` for logger; logger raw detail opt-in only (`include_error_details=false`); `App::on_error` formatter raising falls back safe 500 with both details log-only; custom `extract[T]` non-HTTP errors map to safe 500 + log-only detail; `request_observer` records bounded verb/path/status/outcome and excludes body/headers; early responses have no request id/detail. | 4xx/5xx responses contain no internal detail or headers; logger escapes control/line separators and omits query; default access logs never include raw failure details; observer callback raises swallowed; 5xx detail only in log extension; formatter/extractor errors do not leak. | `web/error_mapping_test.mbt:20-223`, `web/app_error_handler_test.mbt:35-219`, `web/extract_failure_test.mbt:2-30`, `middleware/logger_wbtest.mbt:57-415`, `middleware/logger_test.mbt:4-41`, `middleware/outcome_logger_test.mbt:15-36`, `server/request_outcome_test.mbt:141-427` |
| Canonical paths / routing injection | Canonical path computed once from target; captures reject decoded separators/control; dot segments/malformed escapes 400; guards receive captures. | Encoded unreserved letters/canonical routes match; encoded slash stays in one segment; malformed escapes and control chars are 400; middleware sees canonical path; query excluded from routing; captures decode once. | `web/canonicalization_test.mbt:40-233`, `web/path_shape_test.mbt:27-56`, `web/guard_routing_test.mbt` |
| Framing/header/body limits | Head 16 KiB/100 fields/8 KiB line; duplicate conflicting Content-Length rejected; chunk sizes bounded; per-route body cap default 2 MiB; JSON default 2 MiB bounded by `json_limit`; multipart own limits. | Conflicting framing is 400; duplicate identical Content-Length accepted; oversized chunks rejected without truncation; over-cap body H1/H2 413 before handler; JSON limit shared by all decoders; route limits bounded. | `http/framing_test.mbt:4-41`, `http/hardening_test.mbt:3-18`, `server/body_limit_test.mbt:11-97`, `web/json_limit_test.mbt:26-174`, `web/validation_request_test.mbt:72-157` |
| Trusted proxy | `trusted_proxy(config)` default trusts nobody (empty list is no-op); only peer matching explicit IPv4/IPv6/CIDR may supply `Forwarded` (preferred) or `X-Forwarded-For`; invalid config returns `None`. | Untrusted peer cannot spoof XFF/proto/host; multi-hop chain walks right-to-left skipping trusted proxies; header length/hop count bounded, malformed ignored; `peer_addr()` unchanged; `client_addr()` falls back to socket peer; proto/host require explicit opt-in. | `middleware/trusted_proxy_test.mbt:48-175`, `middleware/trusted_proxy_rate_limit_test.mbt:20` |
| Timeout / request pipeline | `timeout(ms,status=504)` rejects nonpositive durations/statuses outside 400–599; returns `None`; streaming body not covered; timeout cancels cooperatively and wins over late cleanup returns. | Slow handler gets configured timeout status and observes cancellation; fast handler unchanged; keep-alive connection remains usable after a timed-out request; streaming producer finishes independently. | `middleware/timeout_test.mbt:16-74`, `server/timeout_keepalive_test.mbt:2` |

## Audit findings and disposition (2026-12-21)

- **Fixed (defense-in-depth consistency):** `bearer`, `bearer_async`, and
  `jwt_hs256` previously read the first `Authorization` field through
  `req.header` and would authenticate when duplicate singleton headers were
  present, while `basic_auth` already required exactly one. All bearer/JWT
  layers now require exactly one `Authorization` field and reject duplicates
  with the normal challenge; negative regression:
  `middleware/security_matrix_test.mbt:52`.
- **Fixed (follow-up audit hardening):**
  1. `scrypt`/`verify_password` now reject oversized `N`, memory (`N*r`), and
     work (`N*r*p`) parameters before allocation, closing an OOM/CPU path from
     crafted stored PHC hashes (`util/scrypt_test.mbt`, `util/password.mbt`).
  2. `@web.extract[T]` no longer copies arbitrary non-`HttpError` text into a
     400 body; unexpected custom-extractor failures become safe 500s with
     log-only detail (`web/extract_failure_test.mbt`).
  3. Signed-session verification fails closed for negative `max_age` and
     rejects cookies minted without expiry once a positive `max_age` is
     configured (`middleware/session_expiry_test.mbt`).
  4. `security_headers` documentation now states the real boundary: headers
     apply to dispatched responses, not pre-dispatch early errors; pinned by
     `server/early_headers_test.mbt`.
  5. Corrected the vacuous cookie-name assertion in
     `middleware/session_revoke_test.mbt` (`shanhai.store`).
- **Verified no change needed:** session signing/expiry/tamper/rotation/revoke,
  CSRF safe-method and duplicate-cookie behavior, CORS wildcard+credentials,
  security header defaults, JWT negative vectors, password digest length/salt
  checks, rate-limit fail-open/closed and identity isolation, error/log
  non-leakage, canonicalization/framing/body limits, trusted-proxy default
  distrust and bounded parsing, and the V9 timeout/observer/on-error boundaries
  above all have deterministic negative tests.
- **Operational boundaries (documented, not framework defects):** session
  secrets and JWT HS256 secrets must be strong and rotated by the operator;
  `SessionConfig::max_age(0)` is a browser-session cookie without server-side
  expiry (use a positive lifetime when server enforcement is required; a
  negative value fails closed);
  `App::on_error`/global error formatters are application code and must not
  echo secrets; `logger_observer`/`request_metrics` callbacks must stay
  non-blocking; `trusted_proxy` assumes the configured proxy network is
  controlled; CSRF double-submit relies on cookie integrity and deployment
  cookie scope/SameSite as documented in `SECURITY.md`/`AUTHENTICATION.md`.

## Re-running the evidence

```sh
moon test --target native -p lztxwd6666/shanhai-web/middleware
moon test --target native -p lztxwd6666/shanhai-web/web
moon test --target native -p lztxwd6666/shanhai-web/util
moon test --target native -p lztxwd6666/shanhai-web/server
```

The full release/CI gates (`moon check --target native --deny-warn`,
`--target wasm --deny-warn`, native/release/wasm test suites) are listed in
[PRODUCTION-READINESS.md](PRODUCTION-READINESS.md).
