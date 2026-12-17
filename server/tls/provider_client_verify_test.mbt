///|
test "setting client verification is visible on the native server context" {
  if @tls.load_status() == 1 {
    return
  }
  assert_eq(@tls.load_status(), 0)
  let cert = "server/tls/test_fixtures/cert.pem"
  let key = "server/tls/test_fixtures/key.pem"
  let ctx = @tls.Context::new(cert, key)
  defer ctx.close()
  assert_eq(ctx.verify_mode() & 0x03, 0)
  ctx.require_client_cert(ca_file=cert)
  assert_eq(ctx.verify_mode() & 0x03, 0x03)
}
