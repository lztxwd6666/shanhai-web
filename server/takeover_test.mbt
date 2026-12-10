///|
/// A connection takeover (WebSocket, CONNECT) runs outside the request shield.
///
/// The handler owns the raw stream, so it is the only place that can observe a
/// shutdown for an upgraded connection. If it were shielded together with the
/// request, a WebSocket could never be told to go away.
async test "a takeover runs outside the request shield and sees the cancellation" {
  let app = @web.App::new()
  let started = @ref.Ref(false)
  let returned = @ref.Ref(false)
  let app = app.get("/upgrade", _ => {
    @web.Response::text("").upgrade(async fn(sink, _read) {
      started.val = true
      match @async.handle_cancellation(async fn() { @async.sleep(1_000) }) {
        None => @web.BodySink::write(sink, b"GOING-AWAY")
        Some(_) => ()
      }
      returned.val = true
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /upgrade HTTP/1.1\r\nHost: a\r\n\r\n",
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
        wait_until_true(fn() { started.val }, 2_000),
        msg="takeover never started",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("takeover did not return after cancellation")
  }
  assert_true(returned.val)
  assert_true(@utf8.decode_lossy(scripted.written()).contains("GOING-AWAY"))
}
