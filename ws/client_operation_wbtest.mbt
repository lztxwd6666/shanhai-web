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

///|
async fn assert_cancelled_queued_receive(session : ClientSession) -> Unit {
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut received = false
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          started.release()
          if @async.handle_cancellation(() => parked.acquire()) is None {
            cleaned = true
          }
          ignore(session.recv())
          received = true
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
  assert_false(received)
}

///|
async test "cancelled inbox receive preserves both queued messages and connection ownership" {
  for peer_closed in [false, true] {
    let (session, transport) = operation_fixture(3000)
    defer session.abort()
    let first : Message = {
      opcode: Text,
      payload: b"first",
      compressed: false,
    }
    let second : Message = {
      opcode: Binary,
      payload: b"second",
      compressed: false,
    }
    session.inbox.push(first)
    session.inbox.push(second)
    session.inbox_bytes = first.payload.length() + second.payload.length()
    if peer_closed {
      session.observed_close = Some({ code: Some(1000), reason: "done", })
      session.release_transport()
    }
    assert_cancelled_queued_receive(session)
    assert_eq(transport.is_closed(), peer_closed)
    assert_true(session.active is None)
    assert_eq(session.inbox.length(), 2)
    assert_eq(session.inbox_bytes, 11)
    guard session.recv() is Some(message) else {
      fail("missing first queued message")
    }
    assert_eq(message.opcode, first.opcode)
    assert_eq(message.payload, first.payload)
    guard session.recv() is Some(message) else {
      fail("missing second queued message")
    }
    assert_eq(message.opcode, second.opcode)
    assert_eq(message.payload, second.payload)
    assert_eq(session.inbox_bytes, 0)
    if peer_closed {
      assert_eq(session.peer_close().map(close => close.code), Some(Some(1000)))
      let disconnected = try {
        ignore(session.recv())
        false
      } catch {
        ClientSessionError::Disconnected => true
        err => raise err
      }
      assert_true(disconnected)
    } else {
      assert_true(session.peer_close() is None)
      assert_false(transport.is_closed())
    }
  }
}
