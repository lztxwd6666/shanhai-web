///|
/// These tests run in a separate package so the `dlopen`-based binding is
/// exercised the way a consumer uses it, not from inside its own package.

///|
/// Whether no candidate OpenSSL library could be loaded on this host.
///
/// Every test in this package has the same premise: the host has a loadable
/// OpenSSL. Linux CI has OpenSSL 3, and the assertions run there. The macOS
/// runner ships only LibreSSL, not OpenSSL 3, and has no Homebrew keg unless
/// the CI install step succeeds; where no candidate loads, these tests skip.
/// A library that exists but is missing a required symbol reports status 2,
/// which is a real ABI defect and still fails the loadability test below. On
/// a host with the library the original assertions run unchanged.
fn openssl_missing() -> Bool {
  @tls.load_status() == 1
}

///|
test "openssl loadable" {
  if openssl_missing() {
    return
  }
  assert_true(@tls.available(), msg="OpenSSL not loadable on this host")
}

///|
test "bad credentials rejected" {
  if openssl_missing() {
    return
  }
  let r = Ok(@tls.Context::new("nope.pem", "nope.pem")) catch {
    @tls.TlsError::BadCredentials(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
async test "context loads with real credentials" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  ) catch {
    @tls.TlsError::BadCredentials(msg) => fail("bad credentials: \{msg}")
    _ => fail("context failed")
  }
  ctx.close()
}

///|
async test "handshake waits for client bytes" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  ) catch {
    _ => fail("context failed")
  }
  let conn = @tls.Conn::new(ctx) catch { _ => fail("connection failed") }
  defer conn.close()
  assert_eq(conn.handshake(), @tls.Step::NeedMore)
  assert_eq(conn.drain().length(), 0)
}

///|
test "the server context enforces TLS 1.2 as its minimum version" {
  // T2: every context carries the policy, so any connection from it can only
  // negotiate TLS 1.2 or newer.
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  ) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  assert_eq(ctx.min_version(), 0x0303)
}
