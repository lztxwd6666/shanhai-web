///|
/// GOAWAY advertises only the streams that were dispatched to a handler.
///
/// Stream 3 sent a HEADERS frame and half of its declared body, so it was
/// never dispatched; the client must be able to retry it. `last_stream_id()`
/// advances on HEADERS and would advertise 3 here.
async test "GOAWAY excludes a stream whose body never finished" {
  let app = @web.App::new()
  let entered = @ref.Ref(false)
  let app = app.get("/one", _ => {
    entered.val = true
    @async.sleep(100)
    @web.Response::text("one")
  }) catch {
    _ => fail("route")
  }
  let app = app.post("/three", _ => @web.Response::text("three")) catch {
    _ => fail("route")
  }
  let script = H2ShutdownTransport::new(h2_shutdown_script_unfinished_body())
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
        msg="stream 1 was never dispatched",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("serve_h2 did not stop after cancellation")
  }
  let goaways = h2_goaways(script.output.to_bytes())
  match goaways {
    [goaway] =>
      assert_eq(
        goaway.last_stream_id,
        1,
        msg="GOAWAY advertised a stream that was never dispatched",
      )
    _ => fail("expected exactly one GOAWAY, got \{goaways.length()}")
  }
}
