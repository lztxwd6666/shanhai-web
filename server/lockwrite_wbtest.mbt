///|
/// A cancelled `lock_write` releases the connection mutex.
///
/// Cancellation is not catchable, so `acquire → write_all catch → release`
/// leaked the lock when the write was cancelled. The `defer release` is what
/// this test pins: without it the mutex stays held forever.

///|
struct NeverEndingWriteTransport {
  output : @buffer.Buffer
  mut entered : Bool
}

///|
fn NeverEndingWriteTransport::new() -> NeverEndingWriteTransport {
  { output: @buffer.Buffer(), entered: false, }
}

///|
pub impl Transport for NeverEndingWriteTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for NeverEndingWriteTransport with fn read_some(
  _self,
  max_len~,
) {
  ignore(max_len)
  None
}

///|
pub impl Transport for NeverEndingWriteTransport with fn write_all(self, _data) {
  // A write that never completes: the peer is gone or the socket is blocked.
  // Signal entry so the test never guesses when the writer holds the lock.
  self.entered = true
  @async.sleep(60_000)
}

///|
pub impl Transport for NeverEndingWriteTransport with fn close(_self) {

}

///|
async test "a cancelled lock_write releases the mutex" {
  let lock = @async.Mutex::Mutex()
  let transport = NeverEndingWriteTransport::new()
  let t : &Transport = transport
  @async.with_task_group(group => {
    let task = group.spawn(no_wait=true, () => {
      lock_write(lock, t, b"frame") catch {
        _ => ()
      }
    })
    // Yield until the writer has acquired the lock and entered the transport
    // write, instead of guessing its state with a fixed sleep.
    while !transport.entered {
      @async.pause()
    }
    assert_false(lock.try_acquire(), msg="writer never took the lock")
    task.cancel()
    task.wait() catch {
      _ => ()
    }
  })
  let reacquired = lock.try_acquire()
  assert_true(reacquired, msg="cancelled write leaked the mutex")
  if reacquired {
    lock.release()
  }
  // The cancelled write never reached the transport, so nothing was recorded.
  assert_eq(transport.output.length(), 0)
}
