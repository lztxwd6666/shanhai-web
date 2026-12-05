# shanhai/util

Small, dependency-free utilities shared by the framework.

- **Clock.** `now_secs()`, `now_millis()`, `monotonic_millis()`.
- **Random.** `crypto_random(n)` returns platform-provided random bytes (never a
  weak PRNG); `random_token(n)` returns a URL-safe token.
- **Case.** `eq_ignore_case`, `to_lower` — ASCII only, which is all HTTP tokens
  need.
- **SHA-1 and HMAC-SHA1.** Incremental and one-shot. SHA-1 is here for the
  WebSocket handshake and cookie signing, not for password hashing.
- **Extensions.** A string-keyed request-scoped bag middleware uses to pass data
  to handlers.

```moonbit nocheck
let token = random_token(32)                    // String?
let mac = hmac_sha1(secret, payload)            // Bytes
assert_true(constant_time_eq(mac, expected))
```
