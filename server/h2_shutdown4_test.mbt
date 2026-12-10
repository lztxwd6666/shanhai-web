///|
/// A stream that was already dispatched finishes its response on shutdown.
///
/// The handler is accepted work: the cancellation must not cut it off, and the
/// headers plus fixed body are written under the same protection.
async test "a dispatched h2 response survives cancellation" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let app = app.get("/slow", _ => {
    entered.val = true
    @async.sleep(200)
    @web.Response::text("done")
  }) catch {
    _ => fail("route")
  }
  let script = H2ShutdownTransport::new(h2_shutdown_script(1, "/slow"))
  let transport : &Transport = script
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_h2(app, transport) catch {
          _ => ()
        }
      })
      assert_true(
        h2_wait_until(fn() { entered.val }, 2_000),
        msg="handler never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("serve_h2 did not stop after cancellation")
  }
  let body = h2_data_body_of(script.output.to_bytes())
  assert_true(body.contains("done"), msg="response body missing: \{body}")
}
