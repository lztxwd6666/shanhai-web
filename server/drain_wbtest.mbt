///|
/// The drain watchdog: it measures the drain, not the server's uptime, and it
/// only reads the flag after a shutdown cancellation.

///|
/// A callback that records that the deadline fired instead of exiting the
/// test process.
fn drain_fired_recorder(fired : @ref.Ref[Bool]) -> () -> Unit {
  fn() { fired.val = true }
}

///|
async test "the watchdog fires when the drain never completes" {
  let fired = @ref.Ref(false)
  let done = @ref.Ref(false)
  @async.with_task_group(group => {
    let task = group.spawn(no_wait=true, () => {
      watch_drain(50, done, drain_fired_recorder(fired))
    })
    // The watchdog ignores the clock until it is cancelled.
    @async.sleep(10)
    task.cancel()
    task.wait() catch {
      _ => ()
    }
  })
  assert_true(fired.val, msg="the deadline never fired")
}

///|
async test "the watchdog does not fire when the drain completes" {
  let fired = @ref.Ref(false)
  let done = @ref.Ref(false)
  @async.with_task_group(group => {
    let task = group.spawn(no_wait=true, () => {
      // A generous deadline keeps a stalled timer from firing before the test
      // sets `done`; the poll exits as soon as `done` is set.
      watch_drain(5_000, done, drain_fired_recorder(fired))
    })
    @async.sleep(10)
    task.cancel()
    // A sibling finishes the drain while the watchdog is polling.
    @async.sleep(30)
    done.val = true
    task.wait() catch {
      _ => ()
    }
  })
  assert_false(fired.val, msg="the deadline fired after the drain completed")
}

///|
async test "timeout 0 disables the watchdog" {
  let fired = @ref.Ref(false)
  let served = @ref.Ref(false)
  with_drain_deadline(
    Config::new().shutdown_timeout_ms(0),
    fn() { served.val = true },
    on_timeout=fn() { fired.val = true },
  ) catch {
    _ => ()
  }
  assert_true(served.val)
  assert_false(fired.val, msg="timeout 0 must not install a watchdog")
}

///|
/// A non-zero deadline still installs the watchdog, but a completed serve body
/// returns; the watchdog is cancelled with the group and cannot fire.
async test "a completed drain exits without firing the deadline" {
  let fired = @ref.Ref(false)
  let served = @ref.Ref(false)
  with_drain_deadline(
    Config::new().shutdown_timeout_ms(1_000),
    fn() { served.val = true },
    on_timeout=fn() { fired.val = true },
  ) catch {
    _ => ()
  }
  assert_true(served.val)
  assert_false(fired.val)
}

///|
async test "a short drain times out before a later cleanup completes" {
  let fired_at : @ref.Ref[Int64?] = @ref.Ref(None)
  let done = @ref.Ref(false)
  let elapsed = @ref.Ref(0L)
  let waits = []
  poll_drain(
    5,
    done,
    () => fired_at.val = Some(elapsed.val),
    () => elapsed.val,
    delay => {
      waits.push(delay)
      elapsed.val += delay.to_int64()
      if elapsed.val >= 10L {
        done.val = true
      }
    },
  )
  assert_eq(waits, [5])
  assert_eq(fired_at.val, Some(5L))
}

///|
async test "delayed wake leaves only the remaining drain budget to sleep" {
  let fired_at : @ref.Ref[Int64?] = @ref.Ref(None)
  let done = @ref.Ref(false)
  let elapsed = @ref.Ref(0L)
  let waits = []
  poll_drain(
    2_147_483_647,
    done,
    () => fired_at.val = Some(elapsed.val),
    () => elapsed.val,
    delay => {
      waits.push(delay)
      // Simulate a late first wake near the largest supported deadline.
      elapsed.val = if waits.length() == 1 {
        2_147_483_640L
      } else {
        elapsed.val + delay.to_int64()
      }
      if elapsed.val > 2_147_483_647L {
        done.val = true
      }
    },
  )
  assert_eq(waits, [20, 7])
  assert_eq(fired_at.val, Some(2_147_483_647L))
}

///|
async test "an unavailable clock still leaves a finite drain budget" {
  let fired = @ref.Ref(false)
  let waits = []
  poll_drain(29, @ref.Ref(false), drain_fired_recorder(fired), () => -1L, delay => {
    waits.push(delay)
  })
  assert_eq(waits, [20, 9])
  assert_true(fired.val)
}
