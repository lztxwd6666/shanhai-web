///|
/// Test the lifetime of an accepted socket without starting a second TLS
/// implementation. The client connects normally but never begins its session.
async test "the listener releases an accepted socket when the TLS handshake times out" {
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  )
  defer ctx.close()
  let server = bind_test_server()
  defer server.close()
  let client = @socket.Tcp::connect(server.local_addr())
  defer client.close()
  let accepted = server.accept()
  defer accepted.close()
  tls_accept_loop(
    ctx,
    _ => @web.App::new(),
    Config::new().head_timeout_ms(40),
    accepted,
  )
  let closed = try (
    @async.with_timeout(500, async fn() { client.read() }) is None
  ) catch {
    _ => false
  }
  assert_true(closed, msg="server left the timed-out socket open")
  assert_true(
    ctx.min_version() != 0,
    msg="the listener borrowed its TLS context",
  )
}

///|
async test "cancelling a pending TLS handshake releases the accepted socket" {
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  )
  defer ctx.close()
  let server = bind_test_server()
  defer server.close()
  let client = @socket.Tcp::connect(server.local_addr())
  defer client.close()
  let accepted = server.accept()
  defer accepted.close()
  @async.with_task_group(group => {
    let started = @ref.Ref(false)
    let task = group.spawn(no_wait=true, () => {
      started.val = true
      tls_accept_loop(ctx, _ => @web.App::new(), Config::new(), accepted)
    })
    assert_true(accept_wait_until(fn() { started.val }, 1_000))
    task.cancel()
    task.wait() catch {
      _ => ()
    }
  })
  let closed = try (
    @async.with_timeout(500, async fn() { client.read() }) is None
  ) catch {
    _ => false
  }
  assert_true(closed)
}

///|
test "immediate TLS close releases both resources and tolerates repeated cleanup" {
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  )
  defer ctx.close()
  let session = @tls.Conn::new(ctx)
  defer session.close()
  let scripted = ScriptedTransport::new(b"")
  let transport = TlsTransport::{
    socket: scripted,
    tls: session,
    ready: false,
  }
  Transport::close(transport)
  assert_true(scripted.is_closed())
  assert_true(session.closed)
  transport.close_conn()
  assert_true(ctx.min_version() != 0)
}
