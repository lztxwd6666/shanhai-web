///|
async test "SSE confirmation decisions after an elapsed deadline cannot publish a checkpoint" {
  for decision in [ConfirmAndContinue, ConfirmAndStop, DeclineCheckpoint] {
    let parked = @async.Semaphore::Semaphore(1, initial_value=0)
    let mut cleaned = false
    let mut published = false
    let expired = try {
      @async.with_timeout(
        100,
        () => {
          ignore(
            decide_sse_checkpoint(
              Some("saved"),
              Some("next"),
              id => {
                assert_eq(id, "next")
                if @async.handle_cancellation(() => parked.acquire()) is None {
                  cleaned = true
                }
                decision
              },
              None,
            ),
          )
          published = true
        },
        error=ClientError::Timeout,
      )
      false
    } catch {
      ClientError::Timeout => true
      err => raise err
    }
    assert_true(cleaned)
    assert_false(published)
    assert_true(expired)
  }
}

///|
async test "SSE reset decisions after an elapsed deadline cannot publish a reset or decline" {
  for accepted in [false, true] {
    let parked = @async.Semaphore::Semaphore(1, initial_value=0)
    let mut cleaned = false
    let mut published = false
    let expired = try {
      @async.with_timeout(
        100,
        () => {
          ignore(
            decide_sse_checkpoint(
              Some("saved"),
              Some(""),
              _ => fail("an empty ID is not a checkpoint"),
              Some(() => {
                if @async.handle_cancellation(() => parked.acquire()) is None {
                  cleaned = true
                }
                accepted
              }),
            ),
          )
          published = true
        },
        error=ClientError::Timeout,
      )
      false
    } catch {
      ClientError::Timeout => true
      err => raise err
    }
    assert_true(cleaned)
    assert_false(published)
    assert_true(expired)
  }
}

///|
async test "an owner-cancelled SSE checkpoint callback can clean up without advancing" {
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut published = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          ignore(
            decide_sse_checkpoint(
              Some("saved"),
              Some("next"),
              _ => {
                started.release()
                if @async.handle_cancellation(() => parked.acquire()) is None {
                  cleaned = true
                }
                ConfirmAndContinue
              },
              None,
            ),
          )
          published = true
        },
        allow_failure=true,
      )
      started.acquire()
      task.cancel()
      let cancelled = try {
        task.wait()
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
    })
  })
  assert_true(cleaned)
  assert_false(published)
}

///|
async test "uncancelled SSE checkpoint and reset decisions retain their explicit meanings" {
  let prior = Some("saved")
  for
    (decision, expected) in [
      (ConfirmAndContinue, (Some("next"), None)),
      (ConfirmAndStop, (Some("next"), Some(ConfirmedStop))),
      (DeclineCheckpoint, (prior, Some(CheckpointDeclined))),
    ] {
    let result = decide_sse_checkpoint(
      prior,
      Some("next"),
      id => {
        assert_eq(id, "next")
        decision
      },
      None,
    )
    assert_eq(result, expected)
  }
  for
    (accepted, expected) in [
      (true, (None, Some(ConfirmedStop))),
      (false, (prior, Some(CheckpointDeclined))),
    ] {
    assert_eq(
      decide_sse_checkpoint(
        prior,
        Some(""),
        _ => fail("an empty ID is not a checkpoint"),
        Some(() => accepted),
      ),
      expected,
    )
  }
  for observed in [None, Some(""), prior, Some("invalid ")] {
    assert_eq(
      decide_sse_checkpoint(
        prior,
        observed,
        _ => fail("there is no usable checkpoint"),
        None,
      ),
      (prior, Some(NoProgress)),
    )
  }
}

///|
async test "already cancelled SSE batch does not call confirmation" {
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut invoked = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          started.release()
          if @async.handle_cancellation(() => parked.acquire()) is None {
            cleaned = true
          }
          ignore(
            decide_sse_checkpoint(
              Some("saved"),
              Some("next"),
              _ => {
                invoked = true
                ConfirmAndContinue
              },
              None,
            ),
          )
        },
        allow_failure=true,
      )
      started.acquire()
      task.cancel()
      let cancelled = try {
        task.wait()
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
    })
  })
  assert_true(cleaned)
  assert_false(invoked)
}
