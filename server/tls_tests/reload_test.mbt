///|
/// Reload keeps the context usable after an invalid replacement is rejected
/// and rebuilds the configured ALPN and SNI registrations on success.
async test "context reload validates before replacing credentials" {
  if openssl_missing() {
    return
  }
  let ctx = @tls.Context::new(DEFAULT_CERT, DEFAULT_KEY) catch {
    _ => fail("context failed")
  }
  defer ctx.close()
  ctx.add_host("alt.localhost", ALT_CERT, ALT_KEY) catch {
    _ => fail("host registration failed")
  }
  ctx.enable_h2() catch {
    _ => ()
  }
  let before = ctx.min_version()
  let rejected = try {
    ctx.reload("nope.pem", "nope.pem")
    false
  } catch {
    @tls.TlsError::BadCredentials(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(ctx.min_version(), before)
  let conn = @tls.Conn::new(ctx) catch { _ => fail("connection failed") }
  defer conn.close()
  assert_eq(conn.handshake(), @tls.Step::NeedMore)
  let reloaded = try {
    ctx.reload(ALT_CERT, ALT_KEY)
    false
  } catch {
    _ => true
  }
  assert_false(reloaded)
  let again = @tls.Conn::new(ctx) catch { _ => fail("connection failed") }
  defer again.close()
  assert_eq(again.handshake(), @tls.Step::NeedMore)
}
