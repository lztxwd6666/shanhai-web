///|
fn masked_test_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask=b"\x11\x22\x33\x44",
  )
}

///|
/// A normal fragmented attachment stalls in its continuation. Queue Close,
/// application Ping and an inbound ordinary Ping (Pong reply) before failure
/// or cancellation releases the writer.
async fn check_retired_control_writes(cancel_sender : Bool) -> Unit {
  let sent : Array[Bytes] = []
  let mut attempts = 0
  let mut reads = 0
  let reading : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let continuation : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let fail_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let pinging : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let close_queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(
    read=async fn(_) {
      reads += 1
      if reads == 1 {
        reading.put(())
        release_read.get()
        Some(masked_test_frame(Ping, b"catalog"))
      } else {
        None
      }
    },
    write=async fn(wire) {
      attempts += 1
      if attempts == 2 {
        continuation.put(())
        fail_write.get()
        raise Failure("continuation transport failed")
      }
      sent.push(wire)
    },
  )
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let receiver = group.spawn(no_wait=true, () => conn.recv())
      reading.get()
      let sender = group.spawn(no_wait=true, () => {
        conn.try_send_binary(attachment[:])
      })
      continuation.get()
      let closer = group.spawn(async fn() {
        close_queued.put(())
        conn.close()
      })
      close_queued.get()
      @async.pause()
      assert_eq(conn.state(), Open)
      let ping = group.spawn(async fn() {
        pinging.put(())
        conn.ping()
      })
      pinging.get()
      release_read.put(())
      // The read callback can now supply the ordinary Ping while the
      // continuation still holds the writer.
      @async.pause()
      if cancel_sender {
        sender.cancel()
        assert_eq(sender.wait(), Disconnected) catch {
          @async.WaitedTaskAlreadyCancelled => ()
          err => raise err
        }
      } else {
        fail_write.put(())
        assert_eq(sender.wait(), Disconnected)
      }
      closer.wait()
      ping.wait()
      assert_true(receiver.wait() is None)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(conn.state(), Closed)
  // The only accepted write is the initial nonfinal binary frame. Attempt 2
  // was the failed/cancelled continuation; queued control writes never run.
  assert_eq(attempts, 2)
  assert_eq(sent.length(), 1)
  assert_eq(reads, 1)
  conn.ping()
  conn.close()
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(attempts, 2)
}

///|
async test "retired server writer refuses Close Ping and Pong queued behind a failed continuation" {
  check_retired_control_writes(false)
}

///|
async test "retired server writer refuses Close Ping and Pong queued behind a cancelled continuation" {
  check_retired_control_writes(true)
}

///|
async fn check_simultaneous_peer_close(fail_continuation : Bool) -> Unit {
  let sent : Array[Bytes] = []
  let mut attempts = 0
  let write_started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let close_queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let mut read_done = false
  let conn = Conn::new(
    read=async fn(_) {
      peer_read.put(())
      Some(masked_test_frame(Close, b"\x03\xe9"))
    },
    write=async fn(wire) {
      attempts += 1
      if attempts == 2 && fail_continuation {
        raise Failure("continuation transport failed")
      }
      sent.push(wire)
      if sent.length() == 1 {
        write_started.put(())
        release_write.get()
      }
    },
  )
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let sending = group.spawn(() => conn.try_send_binary(attachment[:]))
      write_started.get()
      let closing = group.spawn(async fn() {
        close_queued.put(())
        conn.close()
      })
      close_queued.get()
      @async.pause()
      assert_eq(conn.state(), Open)
      let receiver = group.spawn(async fn() {
        let result = conn.recv()
        read_done = true
        result
      })
      peer_read.get()
      @async.pause()
      // An unsent local request does not own a Close. The received peer
      // Close owns its exact reply behind the complete message.
      assert_eq(conn.state(), Closing)
      assert_false(read_done)
      release_write.put(())
      assert_eq(
        sending.wait(),
        if fail_continuation {
          Disconnected
        } else {
          Sent
        },
      )
      closing.wait()
      assert_true(receiver.wait() is None)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_true(read_done)
  assert_eq(conn.state(), Closed)
  if fail_continuation {
    assert_eq(attempts, 2)
    assert_eq(sent.length(), 1)
    assert_eq(read_sent_data_frame(sent[0]).opcode, Binary)
  } else {
    assert_eq(attempts, 3)
    assert_eq(sent.length(), 3)
    assert_eq(read_sent_data_frame(sent[0]).opcode, Binary)
    assert_eq(read_sent_data_frame(sent[1]).opcode, Continuation)
    let close = read_sent_data_frame(sent[2])
    assert_eq(close.opcode, Close)
    assert_eq(close.payload, b"\x03\xe9")
  }
}

///|
async test "peer Close owns a reply when a local request is still queued and unsent" {
  check_simultaneous_peer_close(false)
}

///|
async test "simultaneous peer Close cannot resurrect a failed fragmented writer" {
  check_simultaneous_peer_close(true)
}

///|
async test "blocked server receive returning after writer retirement does not dispatch the peer bytes" {
  let mut attempts = 0
  let mut reads = 0
  let reading : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(
    read=async fn(_) {
      reads += 1
      if reads == 1 {
        reading.put(())
        release_read.get()
        Some(
          masked_test_frame(Ping, b"catalog") + masked_test_frame(Text, b"late"),
        )
      } else {
        None
      }
    },
    write=wire => {
      ignore(wire)
      attempts += 1
      if attempts == 2 {
        raise Failure("continuation transport failed")
      }
    },
  )
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let receiver = group.spawn(() => conn.recv())
      reading.get()
      assert_eq(conn.try_send_binary(attachment[:]), Disconnected)
      assert_eq(conn.state(), Closed)
      release_read.put(())
      assert_true(receiver.wait() is None)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(attempts, 2)
  assert_eq(reads, 1)
}

///|
async test "a cancelled unsent local Close still owes an exact peer Close reply" {
  let sent : Array[Bytes] = []
  let first_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let local_queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_payload = b"\x03\xe9going"
  let conn = Conn::new(
    read=async fn(_) {
      peer_read.put(())
      Some(masked_test_frame(Close, peer_payload))
    },
    write=async fn(wire) {
      sent.push(wire)
      if sent.length() == 1 {
        first_write.put(())
        release_write.get()
      }
    },
  )
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let sender = group.spawn(() => conn.try_send_binary(attachment[:]))
      first_write.get()
      let local_close = group.spawn(no_wait=true, async fn() {
        local_queued.put(())
        conn.close()
      })
      local_queued.get()
      // The first write still owns the mutex; this local Close cannot
      // have reached the transport before cancellation of its wait.
      @async.pause()
      local_close.cancel()
      local_close.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
      assert_eq(conn.state(), Open)
      let receiver = group.spawn(() => conn.recv())
      peer_read.get()
      @async.pause()
      release_write.put(())
      assert_eq(sender.wait(), Sent)
      assert_true(receiver.wait() is None)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(conn.state(), Closed)
  // A valid peer-initiated Close must not disappear merely because an
  // application had once queued a local Close but cancelled before writing.
  assert_eq(sent.length(), 3)
  assert_eq(read_sent_data_frame(sent[0]).opcode, Binary)
  assert_eq(read_sent_data_frame(sent[1]).opcode, Continuation)
  let reply = read_sent_data_frame(sent[2])
  assert_eq(reply.opcode, Close)
  assert_eq(reply.payload, peer_payload)
  conn.ping()
  conn.close()
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(sent.length(), 3)
}

///|
/// The local Close owns its writer and has begun its transport write after
/// a successful bounded attachment. A peer reply must wait for that actual
/// write: success emits one local Close; cancellation retires, never echoes.
async fn check_in_flight_local_close(cancel_write : Bool) -> Unit {
  let sent : Array[Bytes] = []
  let mut attempts = 0
  let close_started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let permit_close : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let mut read_done = false
  let conn = Conn::new(
    read=async fn(_) {
      peer_read.put(())
      Some(masked_test_frame(Close, b"\x03\xe9"))
    },
    write=async fn(wire) {
      attempts += 1
      if attempts == 3 {
        close_started.put(())
        permit_close.get()
      }
      sent.push(wire)
    },
  )
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  assert_eq(conn.try_send_binary(attachment[:]), Sent)
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let closing = group.spawn(no_wait=true, () => conn.close())
      close_started.get()
      assert_eq(conn.state(), Closing)
      let receiver = group.spawn(async fn() {
        let result = conn.recv()
        read_done = true
        result
      })
      peer_read.get()
      @async.pause()
      assert_eq(conn.state(), Closing)
      assert_false(read_done)
      // Application pings do not overtake or follow an in-flight Close.
      conn.ping()
      if cancel_write {
        closing.cancel()
        let cancelled = try {
          closing.wait()
          false
        } catch {
          @async.WaitedTaskAlreadyCancelled => true
          err => raise err
        }
        assert_true(cancelled)
      } else {
        permit_close.put(())
        closing.wait()
      }
      assert_true(receiver.wait() is None)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_true(read_done)
  assert_eq(conn.state(), Closed)
  assert_eq(attempts, 3)
  if cancel_write {
    assert_eq(sent.length(), 2)
  } else {
    assert_eq(sent.length(), 3)
    let close = read_sent_data_frame(sent[2])
    assert_eq(close.opcode, Close)
    assert_eq(close.payload, b"\x03\xe8")
  }
  conn.ping()
  conn.close()
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(attempts, 3)
}

///|
async test "a peer reply waits for one actually in-flight local Close" {
  check_in_flight_local_close(false)
}

///|
async test "cancelled in-flight local Close retires rather than echoing or leaking its writer" {
  check_in_flight_local_close(true)
}

///|
async test "local Close still answers Ping before the peer Close, never after it" {
  let sent : Array[Bytes] = []
  let mut reads = 0
  let conn = Conn::new(
    read=_ => {
      reads += 1
      match reads {
        1 => Some(masked_test_frame(Ping, b"catalog"))
        2 => Some(masked_test_frame(Close, b"\x03\xe8"))
        _ => None
      }
    },
    write=wire => sent.push(wire),
  )
  conn.close()
  assert_eq(conn.state(), Closing)
  conn.ping()
  assert_true(conn.recv() is None)
  assert_eq(conn.state(), Closed)
  conn.ping()
  conn.close()
  assert_true(conn.recv() is None)
  assert_eq(reads, 2)
  assert_eq(sent.length(), 2)
  assert_eq(read_sent_data_frame(sent[0]).opcode, Close)
  let pong = read_sent_data_frame(sent[1])
  assert_eq(pong.opcode, Pong)
  assert_eq(pong.payload, b"catalog")
}

///|
/// A normal peer Close is observed while a healthy data writer owns the
/// mutex. Cancellation of the waiting echo must retire the connection,
/// not leave an ambiguous Closing state or let that writer report success.
async fn check_cancelled_queued_peer_echo(fragmented : Bool) -> Unit {
  let sent : Array[Bytes] = []
  let mut attempts = 0
  let mut reads = 0
  let write_started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(
    read=async fn(_) {
      reads += 1
      peer_read.put(())
      Some(masked_test_frame(Close, b"\x03\xe8done"))
    },
    write=async fn(wire) {
      attempts += 1
      if attempts == 1 {
        write_started.put(())
        release_write.get()
      }
      sent.push(wire)
    },
  )
  let attachment = if fragmented {
    Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  } else {
    b"catalog"
  }
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let sender = group.spawn(() => conn.try_send_binary(attachment[:]))
      write_started.get()
      let receiver = group.spawn(no_wait=true, () => conn.recv())
      peer_read.get()
      @async.pause()
      assert_eq(conn.state(), Closing)
      // Echo has seen the peer Close but cannot have acquired the writer.
      receiver.cancel()
      let cancelled = try {
        ignore(receiver.wait())
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
      conn.close()
      conn.ping()
      // The already-started transport callback may finish, but no next
      // frame or successful logical message may follow abnormal retirement.
      release_write.put(())
      assert_eq(sender.wait(), Disconnected)
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(conn.state(), Closed)
  assert_eq(attempts, 1)
  assert_eq(sent.length(), 1)
  assert_eq(reads, 1)
  let first = read_sent_data_frame(sent[0])
  assert_eq(first.opcode, Binary)
  assert_eq(first.fin, !fragmented)
  conn.close()
  conn.ping()
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_true(conn.recv() is None)
  assert_eq(attempts, 1)
  assert_eq(reads, 1)
}

///|
async test "cancelled peer Close echo behind a fragmented writer retires without a continuation" {
  check_cancelled_queued_peer_echo(true)
}

///|
async test "cancelled peer Close echo behind a single-frame writer cannot report a successful message" {
  check_cancelled_queued_peer_echo(false)
}

///|
async test "cancelled peer Close observer behind an in-flight local Close also retires" {
  let sent : Array[Bytes] = []
  let mut attempts = 0
  let close_started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let release_close : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let peer_read : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(
    read=async fn(_) {
      peer_read.put(())
      Some(masked_test_frame(Close, b"\x03\xe8"))
    },
    write=async fn(wire) {
      attempts += 1
      close_started.put(())
      release_close.get()
      sent.push(wire)
    },
  )
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let closer = group.spawn(() => conn.close())
      close_started.get()
      assert_eq(conn.state(), Closing)
      let receiver = group.spawn(no_wait=true, () => conn.recv())
      peer_read.get()
      @async.pause()
      receiver.cancel()
      let cancelled = try {
        ignore(receiver.wait())
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
      assert_eq(conn.state(), Closed)
      // Already-started local Close may return, but no second Close or data
      // is admitted after the cancelled observer abandons completion.
      release_close.put(())
      closer.wait()
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(conn.state(), Closed)
  assert_eq(attempts, 1)
  assert_eq(sent.length(), 1)
  assert_eq(read_sent_data_frame(sent[0]).opcode, Close)
  conn.close()
  conn.ping()
  assert_true(conn.recv() is None)
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(attempts, 1)
}
