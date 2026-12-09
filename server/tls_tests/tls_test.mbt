///|
/// These tests run in a separate package so the `dlopen`-based binding is
/// exercised the way a consumer uses it, not from inside its own package.
test "openssl loadable" {
  assert_true(@tls.available(), msg="OpenSSL not loadable on this host")
}

///|
test "bad credentials rejected" {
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
