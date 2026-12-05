///|
/// Graceful shutdown: a response already being produced must survive a cancel
/// signal, so a deploy does not truncate in-flight work.
async test "an in-flight response survives cancellation" {
  let app = @web.App::new()
  let app = app.get("/slow", _ => {
    // Simulates a handler that is still working when the shutdown signal lands.
    @async.protect_from_cancel(async fn() {
      @async.sleep(5)
      @web.Response::text("finished")
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /slow HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      serve_connection(app, conn, Config::new()) catch {
        _ => ()
      }
    })
    @async.sleep(1)
    group.return_immediately()
  })
  assert_true(
    @utf8.decode_lossy(scripted.output.to_bytes()).contains("finished"),
  )
}
