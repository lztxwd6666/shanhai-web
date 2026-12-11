///|
/// Wait until `cond` holds, polling every 5 ms, or until `timeout_ms` elapses.
///
/// Cancellation in this runtime is cooperative: asserting that a handler is
/// running means yielding until it sets a flag, not sleeping a fixed amount.
async fn wait_until_true(cond : () -> Bool, timeout_ms : Int32) -> Bool {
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
/// Graceful shutdown: a response already being produced must survive a cancel
/// signal, so a deploy does not truncate in-flight work.
///
/// The handler is deliberately bare: the server's request boundary is what must
/// keep the response alive, so removing that shield fails this test. A handler
/// that shielded itself would prove nothing.
async test "an in-flight response survives cancellation" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let app = app.get("/slow", _ => {
    // Simulates a handler that is still working when the shutdown signal lands.
    entered.val = true
    @async.sleep(200)
    @web.Response::text("finished")
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /slow HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_connection(app, conn, Config::new()) catch {
          _ => ()
        }
      })
      assert_true(
        wait_until_true(fn() { entered.val }, 2_000),
        msg="handler never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("an accepted request must finish")
  }
  assert_true(@utf8.decode_lossy(scripted.written()).contains("finished"))
}

///|
/// A transport that delivers the first request immediately and the second only
/// after a delay.
///
/// The delay is itself protected from cancellation, so the second request's
/// bytes are guaranteed to reach an already-cancelled server task. That makes
/// the test about the acceptance guard (`is_being_cancelled` after the head
/// read), not about a read that cancellation happened to abort.
struct PacedTransport {
  first : Bytes
  second : Bytes
  mut stage : Int32
  output : @buffer.Buffer
}

///|
fn PacedTransport::new(first : Bytes, second : Bytes) -> PacedTransport {
  { first, second, stage: 0, output: @buffer.Buffer(), }
}

///|
/// The bytes written so far.
pub fn PacedTransport::written(self : PacedTransport) -> Bytes {
  self.output.to_bytes()
}

///|
pub impl Transport for PacedTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for PacedTransport with fn read_some(self, max_len~) {
  ignore(max_len)
  match self.stage {
    0 => {
      self.stage = 1
      Some(self.first)
    }
    1 => {
      // Deliberately tell cancellation to wait: the point is what the server
      // does with bytes that arrive *after* the shutdown signal.
      @async.protect_from_cancel(async fn() { @async.sleep(150) })
      self.stage = 2
      Some(self.second)
    }
    _ => None
  }
}

///|
pub impl Transport for PacedTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for PacedTransport with fn close(_self) {

}

///|
/// A request that arrives after cancellation is not served.
///
/// The first request is answered, then the connection is cancelled while the
/// second request's bytes are on their way. The server must drop the second
/// request at the acceptance boundary instead of dispatching it.
async test "a request that arrives after cancellation is not served" {
  let app = @web.App::new()
  let served = @ref.Ref(0)
  let app = app.get("/first", _ => {
    served.val = served.val + 1
    @web.Response::text("first")
  }) catch {
    _ => fail("route")
  }
  let app = app.get("/second", _ => {
    served.val = served.val + 10
    @web.Response::text("second")
  }) catch {
    _ => fail("route")
  }
  let paced = PacedTransport::new(
    b"GET /first HTTP/1.1\r\nHost: a\r\n\r\n", b"GET /second HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = paced
  let conn = Connection::new(transport)
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_connection(app, conn, Config::new()) catch {
          _ => ()
        }
      })
      assert_true(
        wait_until_true(fn() { served.val == 1 }, 2_000),
        msg="first request was not served",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("server did not return after the second request arrived")
  }
  let out = @utf8.decode_lossy(paced.written())
  assert_eq(out.split("first").count() - 1, 1, msg=out)
  assert_eq(out.split("second").count() - 1, 0, msg=out)
}
