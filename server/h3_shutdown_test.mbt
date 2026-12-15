///|
/// HTTP/3 shutdown: a missing libquiche is a startup error, and a cancelled
/// server releases its UDP port.
///
/// The dynamic release check needs libquiche; without it only the startup
/// error branch runs. The test still compiles everywhere, so the port-release
/// assertion is ready for an environment that has the library.

///|
async fn h3_wait_until_released(
  host : String,
  port : Int32,
  timeout_ms : Int32,
) -> Bool {
  let mut waited = 0
  while waited < timeout_ms {
    let free = try {
      let probe = @quic.UdpServer::bind(host~, port~)
      probe.close()
      true
    } catch {
      _ => false
    }
    if free {
      return true
    }
    @async.sleep(10)
    waited = waited + 10
  }
  false
}

///|
async test "run_h3 without libquiche reports the missing library" {
  if @quic.available() {
    return
  }
  let app = @web.App::new()
  let message = try {
    @server.run_h3(
      app,
      "server/tls/test_fixtures/cert.pem",
      "server/tls/test_fixtures/key.pem",
      config=@server.Config::new(),
    )
    ""
  } catch {
    @server.StartError(m) => m
    _ => ""
  }
  assert_true(message.contains("libquiche"), msg=message)
}

///|
async test "run_h3 releases the UDP port when cancelled" {
  if !@quic.available() {
    return
  }
  // Find a free UDP port, then let run_h3 take it.
  let probe = @quic.UdpServer::bind(host="127.0.0.1", port=0) catch {
    _ => fail("cannot bind a UDP probe socket")
  }
  let port = probe.port()
  probe.close()
  let app = @web.App::new()
  // No watchdog: a stuck drain must not exit the test process.
  let config = @server.Config::new(host="127.0.0.1", port~).shutdown_timeout_ms(
    0,
  )
  @async.with_timeout(10_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        @server.run_h3(
          app,
          "server/tls/test_fixtures/cert.pem",
          "server/tls/test_fixtures/key.pem",
          config~,
        ) catch {
          _ => ()
        }
      })
      // Wait until run_h3 owns the port: a competing bind must fail.
      let mut waited = 0
      let mut bound = false
      while waited < 2_000 {
        let free = try {
          let other = @quic.UdpServer::bind(host="127.0.0.1", port~)
          other.close()
          true
        } catch {
          _ => false
        }
        if !free {
          bound = true
          break
        }
        @async.sleep(10)
        waited = waited + 10
      }
      assert_true(bound, msg="run_h3 never bound the UDP port")
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("run_h3 did not return after cancellation")
  }
  assert_true(
    h3_wait_until_released("127.0.0.1", port, 1_000),
    msg="the UDP port was not released",
  )
}

///|
async test "run_h3 validates the listener before opening QUIC configuration" {
  let config = @server.Config::new().max_connections(0)
  let result = try {
    @server.run_h3(@web.App::new(), "", "", config~)
    "unexpected success"
  } catch {
    @server.StartError(message) => message
    _ => "unexpected error"
  }
  assert_eq(result, "max_connections must be positive")
}
