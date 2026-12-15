///|
async test "failed PostgreSQL rollback cleanup retires only its connection and stops at the failed command" {
  let rollback = "ROLLBACK TO SAVEPOINT shanhai_sp_9"
  let release = "RELEASE SAVEPOINT shanhai_sp_9"
  for
    (failed, expected) in [
      (rollback, [rollback]),
      (release, [rollback, release]),
    ] {
    let commands = []
    let mut closed = 0
    run_rollback_commands(
      true,
      "shanhai_sp_9",
      execute=sql => {
        commands.push(sql)
        if sql == failed {
          raise PgError::Io("cleanup failed")
        }
      },
      retire=() => closed = closed + 1,
    )
    assert_eq(commands, expected)
    assert_eq(closed, 1)
  }
}

///|
async test "successful rollback cleanup leaves its connection open" {
  for
    (nested, expected) in [
      (false, ["ROLLBACK"]),
      (
        true,
        ["ROLLBACK TO SAVEPOINT shanhai_sp_1", "RELEASE SAVEPOINT shanhai_sp_1"],
      ),
    ] {
    let commands = []
    let mut closed = 0
    run_rollback_commands(
      nested,
      "shanhai_sp_1",
      execute=sql => commands.push(sql),
      retire=() => closed = closed + 1,
    )
    assert_eq(commands, expected)
    assert_eq(closed, 0)
  }
}

///|
async test "failed top-level PostgreSQL rollback also retires the connection" {
  let mut closed = false
  run_rollback_commands(
    false,
    "",
    execute=sql => {
      assert_eq(sql, "ROLLBACK")
      raise PgError::Io("cleanup failed")
    },
    retire=() => closed = true,
  )
  assert_true(closed)
}

///|
async test "cancelling PostgreSQL rollback cleanup retires its connection" {
  let mut closed = false
  @async.with_task_group(group => {
    let entered = @async.Queue(kind=Unbounded)
    let pending = group.spawn(() => {
      run_rollback_commands(
        false,
        "",
        execute=async fn(sql) {
          assert_eq(sql, "ROLLBACK")
          entered.put(())
          @async.sleep(60_000)
        },
        retire=() => closed = true,
      )
    })
    entered.get()
    pending.cancel()
  })
  assert_true(closed)
}
