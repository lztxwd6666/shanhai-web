///|
/// A normal takeover return has one cooperative grace for its Close write
/// and the peer reply, not the server's HTTP idle or whole-process drain
/// deadline. A cancelled handler uses the same bound for a best-effort
/// going-away write only.
let handler_close_grace_ms : Int32 = 1000

///|
async fn Conn::finish_returned_handler(self : Conn, await_reply : Bool) -> Unit {
  @async.with_timeout(handler_close_grace_ms, async fn() {
    self.close()
    guard await_reply else { return }
    // No application owns the reader now. Consume the peer's Close and
    // discard any already-in-flight application messages; EOF or an
    // already-closed connection must not force us to wait out the grace.
    while self.close_state is Closing {
      @async.pause()
      if self.recv() is None {
        return
      }
    }
  }) catch {
    _ => if @async.is_being_cancelled() { @async.pause() }
  }
}

///|
async fn Conn::finish_cancelled_handler(self : Conn) -> Unit {
  // If normal closure already began, a cancellation cannot send a second
  // Close. If still open, keep the existing best-effort 1001 behaviour.
  guard self.close_state is Open else { return }
  @async.protect_from_cancel(async fn() {
    @async.with_task_group(group => {
      // Only the join is shielded from outer cancellation. The unshielded
      // child writing Close has its own timer, even if the sink stalls.
      let writer = group.spawn(no_wait=true, () => self.fail(1001))
      group.spawn_bg(no_wait=true, () => {
        @async.sleep(handler_close_grace_ms)
        writer.cancel()
      })
      writer.wait() catch {
        _ => ()
      }
    })
  })
}
