///|
/// A real WebSocket handshake driven through `@server.serve_connection`.
///
/// The unit test in `ws/serve_test.mbt` drives the takeover directly; this one
/// proves the same close frame is produced when the upgrade sits at the end of
/// the HTTP/1.x driver, which is how applications use it.

///|
/// Poll until `cond` holds, yielding to the server task in between.
async fn e2e_wait_until(cond : () -> Bool, timeout_ms : Int32) -> Bool {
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
/// The index just past the HTTP head terminator, or -1.
fn e2e_head_end(bytes : Bytes) -> Int32 {
  let mut i = 0
  while i + 4 <= bytes.length() {
    if bytes[i] == b'\r' &&
      bytes[i + 1] == b'\n' &&
      bytes[i + 2] == b'\r' &&
      bytes[i + 3] == b'\n' {
      return i + 4
    }
    i = i + 1
  }
  -1
}

///|
async test "a websocket closed by a server shutdown sends Close 1001" {
  let app = @web.App::new()
  let started = @ref.Ref(false)
  let app = app.get("/ws", req => {
    let key = @ws.validate(req) catch {
      _ => return @web.Response::text("bad upgrade").status(400)
    }
    @ws.accept(req, key, async fn(_conn) {
      started.val = true
      @async.sleep(1_000)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = @server.ScriptedTransport::new(
    b"GET /ws HTTP/1.1\r\nHost: a\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
  )
  let transport : &@server.Transport = scripted
  let conn = @server.Connection::new(transport)
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        @server.serve_connection(app, conn, @server.Config::new()) catch {
          _ => ()
        }
      })
      assert_true(
        e2e_wait_until(fn() { started.val }, 2_000),
        msg="websocket handler never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("serve_connection did not return after cancellation")
  }
  let wire = scripted.written()
  assert_true(@utf8.decode_lossy(wire).contains("101"), msg="no 101 response")
  let head_end = e2e_head_end(wire)
  assert_true(head_end > 0, msg="no complete response head")
  let tail = wire[head_end:]
  assert_eq(tail.length(), 4, msg="unexpected trailing bytes")
  assert_eq(tail[0].to_int(), 0x88, msg="not a Close frame")
  assert_eq(tail[1].to_int(), 0x02, msg="bad close payload length")
  assert_eq(tail[2].to_int(), 0x03)
  assert_eq(tail[3].to_int(), 0xE9)
}
