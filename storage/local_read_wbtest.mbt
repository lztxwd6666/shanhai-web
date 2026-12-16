///|
async test "local object reader distinguishes missing objects from empty content" {
  let missing = @os_error.from_errno(2, context="offline file read fixture")
  assert_true(missing is @os_error.OsError(NotFound, ..))
  assert_eq(read_local_object("report.txt", () => raise missing), None)
  assert_eq(read_local_object("report.txt", () => b""), Some(b""))
  assert_eq(read_local_object("report.txt", () => b"report"), Some(b"report"))
}

///|
async test "local object reader preserves refusal for ordinary reader errors" {
  let refused = try
    read_local_object("report.txt", () => raise Failure("read failed"))
  catch {
    StorageError::Refused(message) => message == "cannot read report.txt"
    err => raise err
  } noraise {
    _ => false
  }
  assert_true(refused)
}

///|
async test "local object reader leaves cancellation to the calling task" {
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let never : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let was_cancelled = Ref(false)
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      let result = @async.handle_cancellation(() => {
        read_local_object("report.txt", () => {
          started.put(())
          never.get()
          b"report"
        })
      })
      was_cancelled.val = result is None
    })
    started.get()
    task.cancel()
  })
  assert_true(was_cancelled.val)
}
