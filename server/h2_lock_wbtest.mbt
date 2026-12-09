///|
/// White-box test for `lock_write`'s release-under-cancellation.
///
/// `lock_write` acquires the connection write lock, copies a frame sequence,
/// and releases it. If the task is cancelled between acquire and release, the
/// lock must still be released, or every later writer on the connection waits
/// forever on a mutex no one holds. A `defer` is what makes the release
/// happen on the cancellation path; this test pins it.

///|
/// A transport whose write blocks (as a real socket write can), so a
/// cancellation can land while `lock_write` holds the lock.
struct BlockingWrite {
  mut closed : Bool
}

///|
fn BlockingWrite::new() -> BlockingWrite {
  { closed: false, }
}

///|
impl Transport for BlockingWrite with fn peer_addr(_self) {
  None
}

///|
impl Transport for BlockingWrite with fn read_some(self, max_len~) {
  ignore(self)
  ignore(max_len)
  None
}

///|
impl Transport for BlockingWrite with fn write_all(self, data) {
  ignore(self)
  ignore(data)
  // Long enough that an outer 20 ms deadline fires while this holds the lock.
  @async.sleep(10_000)
}

///|
impl Transport for BlockingWrite with fn close(self) {
  self.closed = true
}

///|
async test "lock_write releases the lock when the write is cancelled" {
  let lock = @async.Mutex::Mutex()
  let blocking = BlockingWrite::new()
  let transport : &Transport = blocking
  // Start a write and cancel it while it is inside the transport write, i.e.
  // after acquire and before release.
  let _ = @async.with_timeout_opt(20, async fn() {
    lock_write(lock, transport, b"\x00\x00\x00")
  })
  // If release did not run on the cancellation path, the lock is still held and
  // no later writer can take it. Poll briefly: a leaked lock never frees.
  let mut acquired = false
  let mut tries = 0
  while !acquired && tries < 50 {
    if lock.try_acquire() {
      acquired = true
      lock.release()
    } else {
      @async.sleep(2)
      tries = tries + 1
    }
  }
  assert_true(acquired, msg="lock_write leaked the write lock on cancellation")
  // Read the flag so the transport is observably a real object, not a
  // never-constructed type; the assertion above is the actual check.
  assert_false(blocking.closed, msg="close was not called")
}
