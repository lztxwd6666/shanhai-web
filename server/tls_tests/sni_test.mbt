///|
/// Server-name registration: one context, one certificate per virtual host.
///
/// These tests need OpenSSL 3 on the host; `openssl_missing` (tls_test.mbt)
/// explains when they skip instead of failing.

///|
const DEFAULT_CERT = "server/tls/test_fixtures/cert.pem"

///|
const DEFAULT_KEY = "server/tls/test_fixtures/key.pem"

///|
const ALT_CERT = "server/tls/test_fixtures/alt_cert.pem"

///|
const ALT_KEY = "server/tls/test_fixtures/alt_key.pem"

///|
async test "add_host loads a second certificate" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  let mut failed = false
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    _ => failed = true
  }
  assert_false(failed, msg="the first registration must succeed")
}

///|
async test "refuses a duplicate virtual host" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    _ => fail("the first registration must succeed")
  }
  let mut refused = false
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    @tls.TlsError::BadHost(_) => refused = true
    _ => ()
  }
  assert_true(refused, msg="a duplicate host must be refused")
}

///|
/// The name is reduced to a host identity before it is registered, so two
/// spellings of one name are one host.
async test "a host name is registered after normalization" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  ctx.add_host("ALT.LOCALHOST", ALT_CERT, ALT_KEY) catch {
    _ => fail("the first registration must succeed")
  }
  let mut refused = false
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    @tls.TlsError::BadHost(_) => refused = true
    _ => ()
  }
  assert_true(refused, msg="the same host in another spelling must be refused")
}

///|
async test "rejects a name that cannot match a Host" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  let mut refused = false
  ctx.add_host("user@x", ALT_CERT, ALT_KEY) catch {
    @tls.TlsError::BadHost(_) => refused = true
    _ => ()
  }
  assert_true(refused, msg="a name that is not a host must be refused")
}

///|
async test "a certificate that cannot be loaded is a credentials error" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  let mut refused = false
  ctx.add_host("alt.localhost", "nope.pem", "nope.pem") catch {
    @tls.TlsError::BadCredentials(_) => refused = true
    _ => ()
  }
  assert_true(refused, msg="a missing certificate must be a credentials error")
}

///|
async test "close is idempotent and add_host after close fails" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    _ => fail("the registration must succeed")
  }
  ctx.close()
  ctx.close()
  let mut refused = false
  ctx.add_host("other.localhost", ALT_CERT, ALT_KEY) catch {
    @tls.TlsError::BadHost(_) => refused = true
    _ => ()
  }
  assert_true(refused, msg="a closed context must refuse another host")
}
