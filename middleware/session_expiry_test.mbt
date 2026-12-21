///|
/// Signed session cookies must carry an issue time and an expiry, and must use
/// a modern MAC. Without an expiry a stolen cookie lives as long as its secret;
/// `max_age` only told the browser to drop it, which an attacker ignores.

///|
fn exp_config() -> SessionConfig {
  SessionConfig::new(secret=@utf8.encode("0123456789abcdef0123456789abcdef")).max_age(
    60,
  )
}

///|
test "a signed cookie round-trips within its lifetime" {
  let config = exp_config()
  let now = 1_700_000_000L
  let cookie = sign_cookie_at(config, @utf8.encode("user=ada"), now)
  assert_eq(verify_cookie_at(config, cookie, now + 30L), Some(b"user=ada"))
}

///|
test "a cookie past its expiry is rejected" {
  let config = exp_config()
  let now = 1_700_000_000L
  let cookie = sign_cookie_at(config, @utf8.encode("user=ada"), now)
  assert_eq(verify_cookie_at(config, cookie, now + 61L), None)
}

///|
test "a timestamp in the far future is rejected" {
  let config = exp_config()
  let now = 1_700_000_000L
  let cookie = sign_cookie_at(config, @utf8.encode("user=ada"), now)
  // A clock far behind the cookie's issue time is not trusted.
  assert_eq(verify_cookie_at(config, cookie, now - 3600L), None)
}

///|
test "a payload change is rejected" {
  let config = exp_config()
  let now = 1_700_000_000L
  let cookie = sign_cookie_at(config, @utf8.encode("role=user"), now)
  let first = match cookie.find(".") {
    Some(i) => i
    None => fail("no iat")
  }
  let after = cookie[first + 1:]
  let second_rel = match after.find(".") {
    Some(i) => i
    None => fail("no exp")
  }
  let second = first + 1 + second_rel
  let last = match cookie.rev_find(".") {
    Some(i) => i
    None => fail("no signature")
  }
  // Replace the payload, keep iat/exp and the old signature.
  let tampered = cookie[:second + 1] +
    @percent.encode_bytes(b"role=admin") +
    cookie[last:]
  assert_eq(verify_cookie_at(config, tampered, now), None)
}

///|
test "the signature is HMAC-SHA256 (64 hex characters)" {
  let config = exp_config()
  let cookie = sign_cookie_at(config, @utf8.encode("v"), 1_700_000_000L)
  let dot = match cookie.rev_find(".") {
    Some(i) => i
    None => fail("no signature")
  }
  assert_eq(cookie.length() - dot - 1, 64)
}

///|
test "the legacy payload.signature format is rejected" {
  // The old format carried no iat/exp; accepting it would let an old cookie
  // bypass the expiry rule entirely.
  let config = exp_config()
  let value = @percent.encode_bytes(b"user=ada")
  let mac = @util.hmac_sha1(config.secret, b"user=ada")
  let legacy = value + "." + @util.hex(mac)
  assert_eq(verify_cookie_at(config, legacy, 1_700_000_000L), None)
}

///|
test "negative max_age fails closed instead of disabling expiry" {
  let secret = @utf8.encode("0123456789abcdef0123456789abcdef")
  let now = 1_700_000_000L
  let bad = SessionConfig::new(secret~).max_age(-1)
  let bad_cookie = sign_cookie_at(bad, @utf8.encode("user=ada"), now)
  assert_eq(verify_cookie_at(bad, bad_cookie, now), None)
  let good = SessionConfig::new(secret~).max_age(60)
  let good_cookie = sign_cookie_at(good, @utf8.encode("user=ada"), now)
  assert_eq(verify_cookie_at(bad, good_cookie, now), None)
}

///|
test "a cookie minted without expiry is rejected once max_age is enabled" {
  let secret = @utf8.encode("0123456789abcdef0123456789abcdef")
  let now = 1_700_000_000L
  let session_only = SessionConfig::new(secret~)
  let cookie = sign_cookie_at(session_only, @utf8.encode("user=ada"), now)
  let expiring = session_only.max_age(60)
  assert_eq(verify_cookie_at(expiring, cookie, now + 1L), None)
  assert_eq(
    verify_cookie_at(session_only, cookie, now + 10_000L),
    Some(b"user=ada"),
  )
}
