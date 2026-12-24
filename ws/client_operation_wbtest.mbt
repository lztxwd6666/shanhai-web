///|
fn operation_fixture(
  timeout_ms : Int32,
) -> (ClientSession, @server.ScriptedTransport) {
  let transport = @server.ScriptedTransport::new(b"")
  (
    ClientSession::from_opening(transport, timeout_ms, None, false, b""),
    transport,
  )
}

///|
async test "owned operation deadline is Timeout, not local abort" {
  let (session, transport) = operation_fixture(10)
  let empty : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let timeout = try {
    @async.with_timeout(1000, () => session.operation(() => empty.get()))
    false
  } catch {
    ClientSessionError::Timeout => true
    err => raise err
  }
  assert_true(timeout)
  assert_true(transport.is_closed())
  assert_true(session.peer_close() is None)
}

///|
async test "owned operation task cancellation remains structured cancellation" {
  let (session, transport) = operation_fixture(3000)
  let entered : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let empty : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(() => {
        session.operation(() => {
          entered.put(())
          empty.get()
        })
      })
      entered.get()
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
  assert_true(transport.is_closed())
  assert_true(session.peer_close() is None)
}

///|
async test "owned operation peer EOF without a Close stays UnexpectedEof" {
  let (session, transport) = operation_fixture(3000)
  let eof = try {
    session.recv() |> ignore
    false
  } catch {
    ClientSessionError::UnexpectedEof => true
    err => raise err
  }
  assert_true(eof)
  assert_true(transport.is_closed())
  assert_true(session.peer_close() is None)
}
