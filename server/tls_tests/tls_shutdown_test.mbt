///|
/// Cancelling `run_tls` must close its listener promptly, not after the last
/// accepted connection ends.
///
/// The test needs OpenSSL 3 on the host; `openssl_missing` (tls_test.mbt)
/// explains when it skips instead of failing.

///|
/// The numeric port of a socket address.
fn tls_test_port(addr : @socket.Addr) -> Int32 raise {
  let text = addr.to_string()
  let parts = text.split(":").to_array()
  @string.parse_int(parts[parts.length() - 1])
}

///|
/// Whether a TCP connect to `addr` succeeds. Used to observe when the listener
/// is bound and, after cancellation, when it is gone.
async fn tls_connect_ok(addr : @socket.Addr) -> Bool {
  try {
    let conn = @socket.Tcp::connect(addr)
    conn.close()
    true
  } catch {
    _ => false
  }
}

///|
async test "cancelling run_tls releases the listener" {
  if openssl_missing() {
    return
  }
  // Reserve a port, then hand it to run_tls: a fixed port is needed to prove
  // that the same address can be bound again after cancellation.
  let probe_addr = @socket.Addr::parse("127.0.0.1:0") catch {
    _ => fail("bad probe address")
  }
  let probe = @socket.TcpServer(probe_addr) catch {
    _ => fail("cannot bind the probe listener")
  }
  let addr = probe.local_addr()
  let port = tls_test_port(addr) catch {
    _ => fail("cannot read the probe port")
  }
  probe.close()
  let app = @web.App::new()
  // No watchdog: a stuck drain must not exit the test process.
  let config = @server.Config::new(host="127.0.0.1", port~).shutdown_timeout_ms(
    0,
  )
  @async.with_timeout(10_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        @server.run_tls(
          app,
          "server/tls/test_fixtures/cert.pem",
          "server/tls/test_fixtures/key.pem",
          config~,
        ) catch {
          _ => ()
        }
      })
      let mut bound = false
      let mut waited = 0
      while waited < 2_000 {
        if tls_connect_ok(addr) {
          bound = true
          break
        }
        @async.sleep(10)
        waited = waited + 10
      }
      assert_true(bound, msg="run_tls never bound the port")
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("run_tls did not return after cancellation")
  }
  let rebound = try {
    // SO_REUSEADDR keeps a lingering TIME_WAIT from a probe connection from
    // masking the real assertion: a still-open listener would refuse the bind
    // even with it.
    let server = @socket.TcpServer(addr, reuse_addr=true)
    server.close()
    true
  } catch {
    _ => false
  }
  assert_true(rebound, msg="the TLS listener was not released")
}
