///|
async test "attempt timeout includes waiting for acquisition" {
  let empty : @async.Queue[Int32] = @async.Queue(kind=Unbounded)
  let mut exchanges = 0
  let mut discarded = 0
  let hit = try {
    @async.with_timeout(1000, () => {
      timed_attempt(
        10,
        () => {
          empty.get() catch {
            _ => raise ClientError::Connect("queue closed")
          }
        },
        conn => {
          exchanges += 1
          conn
        },
        _ => discarded += 1,
      )
    })
    |> ignore
    false
  } catch {
    ClientError::Timeout => true
    err => raise err
  }
  assert_true(hit)
  assert_eq(exchanges, 0)
  assert_eq(discarded, 0)
}

///|
async test "a connection returned during cancellation is discarded exactly once" {
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release : @async.Queue[Int32] = @async.Queue(kind=Unbounded)
  let discarded : Array[Int32] = []
  let mut exchanges = 0
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let attempt = group.spawn(no_wait=true, () => {
        timed_attempt(
          10000,
          () => {
            @async.protect_from_cancel(() => {
              started.put(())
              release.get()
            }) catch {
              _ => raise ClientError::Connect("queue closed")
            }
          },
          conn => {
            exchanges += 1
            conn
          },
          conn => discarded.push(conn),
        )
        |> ignore
      })
      started.get()
      attempt.cancel()
      release.put(7)
      attempt.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
    })
  })
  assert_eq(exchanges, 0)
  assert_eq(discarded, [7])
}

///|
async test "a successful attempt hands off its connection without discarding it" {
  let mut discarded = 0
  let result = timed_attempt(1000, () => 7, conn => (conn, "ok"), _ => {
    discarded += 1
  })
  assert_eq(result, (7, "ok"))
  assert_eq(discarded, 0)
}

///|
async test "an acquisition error remains a connect error" {
  let hit = try {
    timed_attempt(
      1000,
      () => raise ClientError::Connect("offline fixture"),
      (conn : Int32) => conn,
      _ => abort("no connection to discard"),
    )
    |> ignore
    false
  } catch {
    ClientError::Connect("offline fixture") => true
    err => raise err
  }
  assert_true(hit)
}

///|
async test "a failed exchange discards the connection and preserves its error" {
  let discarded : Array[Int32] = []
  let hit = try {
    let _result : Unit = timed_attempt(
      1000,
      () => 7,
      _ => raise ClientError::Io("offline fixture"),
      conn => discarded.push(conn),
    )
    false
  } catch {
    ClientError::Io("offline fixture") => true
    err => raise err
  }
  assert_true(hit)
  assert_eq(discarded, [7])
}
