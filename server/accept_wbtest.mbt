///|
/// Shutdown ordering of the listener.
///
/// The old loop (`TcpServer::run_forever`) keeps the port bound until every
/// accepted connection ends, so a client can still connect during a drain and
/// is never served. `serve_connections` closes the listener first, then waits.
/// The control test pins the old behaviour so the fix is measured against the
/// defect it removes.

///|
/// Poll until `cond` holds, yielding to the server task in between.
async fn accept_wait_until(cond : () -> Bool, timeout_ms : Int32) -> Bool {
  let mut waited = 0
  while waited < timeout_ms {
    if cond() {
      return true
    }
    @async.sleep(5)
    waited = waited + 5
  }
  cond()
}

///|
/// A loopback listener on an OS-assigned port.
async fn bind_test_server() -> @socket.TcpServer {
  let addr = @socket.Addr::parse("127.0.0.1:0") catch {
    _ => fail("cannot build a loopback address")
  }
  @socket.TcpServer(addr) catch {
    _ => fail("cannot bind a test listener")
  }
}

///|
/// Whether a TCP connect to `addr` is refused.
async fn connect_refused(addr : @socket.Addr) -> Bool {
  try {
    let conn = @socket.Tcp::connect(addr)
    conn.close()
    false
  } catch {
    _ => true
  }
}

///|
/// Control: the old implementation accepts new clients during a drain.
async test "control: run_forever keeps the listener bound during the drain" {
  let server = bind_test_server()
  let addr = server.local_addr()
  let accepted = @ref.Ref(false)
  let finished = @ref.Ref(false)
  // The handler waits on a gate the test releases after probing the listener:
  // the drain stays in flight without a real-time sleep.
  let gate = @async.Semaphore::Semaphore(1, initial_value=0)
  @async.with_timeout(10_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        server.run_forever(tcp => {
          accepted.val = true
          // A shield stands in for the old whole-connection protection: the
          // handler is what keeps the drain alive under cancellation.
          @async.protect_from_cancel(async fn() { gate.acquire() })
          finished.val = true
          ignore(tcp)
        }) catch {
          _ => ()
        }
      })
      let first = @socket.Tcp::connect(addr) catch {
        _ => fail("first client could not connect")
      }
      assert_true(
        accept_wait_until(fn() { accepted.val }, 2_000),
        msg="first connection was not accepted",
      )
      task.cancel()
      for _ in 0..<4 {
        @async.pause()
      }
      assert_false(finished.val, msg="handler drained before the probe")
      let second = @socket.Tcp::connect(addr) catch {
        _ => fail("control: the old implementation must keep the port bound")
      }
      second.close()
      gate.release()
      task.wait() catch {
        _ => ()
      }
      assert_true(finished.val, msg="the accepted handler must finish")
      first.close()
    })
  }) catch {
    _ => fail("control test timed out")
  }
}

///|
/// The fix: cancellation closes the listener while an accepted connection is
/// still draining.
async test "cancellation closes the listener while a request drains" {
  let server = bind_test_server()
  let addr = server.local_addr()
  let accepted = @ref.Ref(false)
  let finished = @ref.Ref(false)
  let gate = @async.Semaphore::Semaphore(1, initial_value=0)
  @async.with_timeout(10_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_connections(server, Config::new(), tcp => {
          accepted.val = true
          @async.protect_from_cancel(async fn() { gate.acquire() })
          finished.val = true
          tcp.close()
        })
      })
      let first = @socket.Tcp::connect(addr) catch {
        _ => fail("first client could not connect")
      }
      assert_true(
        accept_wait_until(fn() { accepted.val }, 2_000),
        msg="first connection was not accepted",
      )
      task.cancel()
      // Yield until the cancelled accept loop closes its listener. The
      // handler cannot finish until the test releases the gate.
      let mut refused = false
      for _ in 0..<1_000 {
        if connect_refused(addr) {
          refused = true
          break
        }
        @async.pause()
      }
      assert_true(
        refused,
        msg="the listener stayed bound while a request drained",
      )
      assert_false(finished.val, msg="connection drained before the probe")
      gate.release()
      task.wait() catch {
        _ => ()
      }
      assert_true(finished.val, msg="the accepted connection must drain")
      first.close()
    })
  }) catch {
    _ => fail("fix test timed out")
  }
}

///|
/// The public entry point has the same ordering: `serve_forever` releases the
/// listener as soon as it is cancelled, and the request already accepted still
/// completes.
async test "serve_forever releases the public listener mid-drain" {
  let server = bind_test_server()
  let addr = server.local_addr()
  let entered = @ref.Ref(false)
  let finished = @ref.Ref(false)
  let gate = @async.Semaphore::Semaphore(1, initial_value=0)
  let app = @web.App::new()
  let app = app.get("/", _ => {
    entered.val = true
    @async.protect_from_cancel(async fn() { gate.acquire() })
    finished.val = true
    @web.Response::text("done")
  }) catch {
    _ => fail("route")
  }
  @async.with_timeout(10_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_forever(app, server, Config::new()) catch {
          _ => ()
        }
      })
      let client = @socket.Tcp::connect(addr) catch {
        _ => fail("client could not connect")
      }
      client.write(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n") catch {
        _ => fail("client could not write the request")
      }
      assert_true(
        accept_wait_until(fn() { entered.val }, 2_000),
        msg="handler never ran",
      )
      task.cancel()
      let mut refused = false
      for _ in 0..<1_000 {
        if connect_refused(addr) {
          refused = true
          break
        }
        @async.pause()
      }
      assert_true(
        refused,
        msg="the public listener stayed bound during the drain",
      )
      assert_false(finished.val, msg="handler finished before the probe")
      gate.release()
      task.wait() catch {
        _ => ()
      }
      assert_true(finished.val, msg="the accepted response must finish")
      let response = client.read() catch { _ => None }
      match response {
        Some(bytes) =>
          assert_true(
            @utf8.decode_lossy(bytes).contains("done"),
            msg="the response body was not written",
          )
        None => fail("no response bytes")
      }
      client.close()
    })
  }) catch {
    _ => fail("public test timed out")
  }
}
