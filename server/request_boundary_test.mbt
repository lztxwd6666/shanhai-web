///|
/// A streaming producer must stop when the request boundary is cancelled.
///
/// It runs under `handle_cancellation` outside any shield, so the next await
/// after the shutdown signal ends it. If it were shielded (or the whole
/// response write were), this test would hang until its timeout instead of
/// returning with a truncated chunked body.
async test "a cancelled stream producer stops instead of running forever" {
  let app = @web.App::new()
  let ticks = @ref.Ref(0)
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      for ;; {
        @web.BodySink::write(sink, b"tick")
        ticks.val = ticks.val + 1
        @async.sleep(100)
      }
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /sse HTTP/1.1\r\nHost: a\r\n\r\n")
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
        wait_until_true(fn() { ticks.val >= 1 }, 2_000),
        msg="producer never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("cancelled producer did not stop")
  }
  let out = @utf8.decode_lossy(scripted.written())
  assert_true(ticks.val < 10, msg="ticks=\{ticks.val}")
  // A truncated chunked body ends with the connection close, not with the
  // terminating zero chunk: writing that chunk would falsely report a complete
  // response.
  assert_false(out.has_suffix("0\r\n\r\n"), msg=out)
}
