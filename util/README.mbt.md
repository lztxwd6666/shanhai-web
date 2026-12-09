# shanhai/util

Small, dependency-free utilities shared by the framework.

- **Clock.** `now_millis()` (epoch milliseconds) and `now_amz()` (an AWS SigV4
  timestamp). Sub-second timers and monotonic clocks belong to the async
  runtime, not this package.
- **Random.** `crypto_random(n)` returns platform-provided random bytes (never a
  weak PRNG); `random_token(n)` returns a URL-safe token.
- **Case.** `eq_ignore_case`, `to_lower` — ASCII only, which is all HTTP tokens
  need.
- **SHA-1 and HMAC-SHA1.** Incremental and one-shot. SHA-1 is here for the
  WebSocket handshake, not for password hashing or session signing (sessions
  use HMAC-SHA256).
- **Extensions.** A string-keyed request-scoped bag middleware uses to pass data
  to handlers.
- **SHA-256 and HMAC-SHA256.** Incremental and one-shot; the base for AWS SigV4
  and PBKDF2.
- **PBKDF2-HMAC-SHA256.** RFC 8018, checked against the published vectors.
- **scrypt.** RFC 7914, checked against all three RFC vectors.
- **Passwords.** `hash_password` and `verify_password` produce and check a
  self-describing `$scrypt$n=…,r=…,p=…$salt$hash` string, so parameters can be
  raised later without breaking old hashes. `needs_rehash` tells a login path
  when to upgrade. Verification is constant-time.

```moonbit nocheck
let stored = try hash_password(user_supplied)
let ok = try verify_password(user_supplied, stored)
if ok && needs_rehash(stored) {
  // Re-hash with the current cost and store the new value.
}
```

```moonbit nocheck
let token = random_token(32)                    // String?
let mac = hmac_sha1(secret, payload)            // Bytes
assert_true(constant_time_eq(mac, expected))
```
