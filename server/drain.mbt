///|
/// The graceful-drain deadline.
///
/// Cancellation already means "stop accepting, drain accepted work". These
/// private helpers add the hard bound that makes the promise enforceable: a
/// handler that never returns must not keep the process alive forever.

///|
/// How often the watchdog re-checks the drain flag once shutdown has started.
const DRAIN_POLL_MS : Int32 = 20

///|
/// Wait for a shutdown cancellation, then allow `timeout_ms` for the drain to
/// finish before calling `on_timeout`.
///
/// The clock starts at cancellation, not at startup: the watchdog is idle
/// (with no timer) while the server is simply serving. After the signal, the
/// remaining wait is protected so cleanup code in this coroutine can run to
/// completion; `on_timeout` fires only when `done` is still false at the
/// deadline.
async fn watch_drain(
  timeout_ms : Int32,
  done : @ref.Ref[Bool],
  on_timeout : () -> Unit,
) -> Unit {
  let shutdown = @async.Cond::Cond()
  let outcome = @async.handle_cancellation(async fn() { shutdown.wait() })
  match outcome {
    Some(_) => return
    None => ()
  }
  @async.protect_from_cancel(() => {
    enforce_drain_budget(
      @bench.monotonic_clock_start(),
      timeout_ms,
      done,
      on_timeout,
    )
  })
}

///|
/// Apply one hard budget starting at the supplied shutdown transition.
async fn enforce_drain_budget(
  start : @bench.Timestamp,
  timeout_ms : Int32,
  done : @ref.Ref[Bool],
  on_timeout : () -> Unit,
) -> Unit {
  poll_drain(
    timeout_ms,
    done,
    on_timeout,
    () => {
      let elapsed_us = @bench.monotonic_clock_end(start)
      if elapsed_us.is_nan() {
        -1L
      } else {
        (elapsed_us / 1000.0).to_int64()
      }
    },
    @async.sleep,
  )
}

///|
/// Poll for completion without waiting past the remaining budget.
async fn poll_drain(
  timeout_ms : Int32,
  done : @ref.Ref[Bool],
  on_timeout : () -> Unit,
  elapsed_ms : () -> Int64,
  sleep : async (Int32) -> Unit noraise,
) -> Unit {
  let deadline = timeout_ms.to_int64()
  let mut waited = 0L
  while !done.val {
    if waited >= deadline {
      on_timeout()
      return
    }
    let remaining = deadline - waited
    let delay = if remaining < DRAIN_POLL_MS.to_int64() {
      remaining.to_int()
    } else {
      DRAIN_POLL_MS
    }
    sleep(delay)
    let measured = elapsed_ms()
    // If the clock is unavailable, keep a finite budget based on the sleeps.
    waited = if measured < 0L { waited + delay.to_int64() } else { measured }
  }
}

///|
/// Run a serve body with the hard drain deadline installed.
///
/// The serve body is `Unit`; its startup errors are the caller's to raise or
/// swallow. With `shutdown_timeout_ms <= 0` no watchdog exists at all, which is
/// what an in-process embedding needs: a stuck drain cannot call
/// `@env.exit(1)` out from under the host process.
async fn with_drain_deadline(
  config : Config,
  serve : async () -> Unit,
  on_timeout~ : () -> Unit = fn() { @env.exit(1) },
) -> Unit {
  if config.shutdown_timeout_ms <= 0 {
    serve() catch {
      _ => ()
    }
    return
  }
  let done = @ref.Ref(false)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      watch_drain(config.shutdown_timeout_ms, done, on_timeout)
    })
    // Set before this body unwinds, so a completed drain is visible to the
    // watchdog even when the body itself is exiting through a cancellation.
    defer {
      done.val = true
    }
    serve() catch {
      _ => ()
    }
  }) catch {
    // The group reports cancellation when the serve body was cancelled; the
    // deadline and the drain already ran, so there is nothing left to do.
    _ => ()
  }
}
