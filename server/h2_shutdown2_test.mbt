///|
/// GOAWAY must go out as soon as the shutdown signal lands, not after every
/// dispatched response has drained. The peer needs it early to stop opening
/// new streams and to know which ones may be retried.
async test "GOAWAY is sent before the drain finishes" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let returned = @ref.Ref(false)
  let app = app.get("/slow", _ => {
    entered.val = true
    @async.sleep(400)
    returned.val = true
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
      let mut saw_goaway = false
      let mut waited = 0
      while waited < 1_000 {
        if h2_goaways(script.output.to_bytes()).length() > 0 {
          saw_goaway = true
          break
        }
        @async.sleep(10)
        waited = waited + 10
      }
      assert_true(saw_goaway, msg="no GOAWAY within 1s")
      assert_false(returned.val, msg="GOAWAY arrived only after the drain")
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("serve_h2 did not stop after cancellation")
  }
}
