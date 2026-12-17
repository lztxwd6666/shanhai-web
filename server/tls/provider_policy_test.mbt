///|
test "standalone provider policy check needs no credentials or connection" {
  if @tls.load_status() == 1 {
    let unavailable = try {
      @tls.check_provider_policy()
      false
    } catch {
      @tls.TlsError::OpenSslUnavailable => true
      _ => false
    }
    assert_true(unavailable)
    return
  }
  assert_eq(@tls.load_status(), 0)
  @tls.check_provider_policy()
  @tls.check_provider_policy()
}

///|
test "provider preflight is distinct from credential validation" {
  if @tls.load_status() == 1 {
    return
  }
  assert_eq(@tls.load_status(), 0)
  @tls.check_provider_policy()
  let cert = "server/tls/test_fixtures/cert.pem"
  let key = "server/tls/test_fixtures/key.pem"
  let wrong_key = "server/tls/test_fixtures/alt_key.pem"
  let rejected = try {
    let ctx = @tls.Context::new(cert, wrong_key)
    ctx.close()
    false
  } catch {
    @tls.TlsError::BadCredentials(detail) => !detail.is_empty()
    _ => false
  }
  assert_true(rejected)
  let ctx = @tls.Context::new(cert, key)
  defer ctx.close()
  assert_eq(ctx.min_version(), 0x0303)
  @tls.check_provider_policy()
}
