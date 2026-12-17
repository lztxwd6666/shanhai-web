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
