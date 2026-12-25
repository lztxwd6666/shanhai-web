///|
fn read_sent_data_frame(wire : Bytes) -> Frame raise {
  guard decode(wire[:], is_client=false) is Decoded::Frame(frame, used) else {
    fail("expected complete bounded frame")
  }
  assert_eq(used, wire.length())
  frame
}

///|
async test "server binary attachment stays within the default frame payload limit" {
  let sent : Array[Bytes] = []
  let conn = Conn::new(read=_ => None, write=wire => sent.push(wire))
  let first = Bytes::from_array(FixedArray::make(64 * 1024, b'\xff'))
  let tail = b"\x00catalog"
  let attachment = first + tail
  assert_eq(conn.try_send_binary(first[:]), Sent)
  assert_eq(sent.length(), 1)
  let exact = read_sent_data_frame(sent[0])
  assert_eq(exact.opcode, Binary)
  assert_true(exact.fin)
  assert_eq(exact.payload, first)
  sent.clear()
  assert_eq(conn.try_send_binary(attachment[:]), Sent)
  assert_eq(sent.length(), 2)
  let a = read_sent_data_frame(sent[0])
  let b = read_sent_data_frame(sent[1])
  assert_eq(a.opcode, Binary)
  assert_false(a.fin)
  assert_false(a.rsv1)
  assert_eq(a.payload, first)
  assert_eq(b.opcode, Continuation)
  assert_true(b.fin)
  assert_false(b.rsv1)
  assert_eq(b.payload, tail)
}

///|
async test "server text fragments can split a UTF-8 scalar without losing any bytes" {
  let sent : Array[Bytes] = []
  let conn = Conn::new(read=_ => None, write=wire => sent.push(wire))
  let document = "a".repeat(64 * 1024 - 1) + "書架"
  let payload = @utf8.encode(document)
  assert_eq(conn.try_send_text(document), Sent)
  assert_eq(sent.length(), 2)
  let a = read_sent_data_frame(sent[0])
  let b = read_sent_data_frame(sent[1])
  assert_eq(a.opcode, Text)
  assert_false(a.fin)
  assert_eq(a.payload.length(), 64 * 1024)
  assert_eq(a.payload[a.payload.length() - 1], b'\xe6')
  assert_eq(b.opcode, Continuation)
  assert_true(b.fin)
  assert_eq(a.payload + b.payload, payload)
}

///|
async test "server compressed text has RSV1 only on the first bounded frame" {
  // A deterministic 120 KiB-ish catalog document has enough entropy for its
  // actual deflate output to remain above the 64 KiB framing threshold.
  let data = @buffer.Buffer()
  let mut state = 0x6D2B79F5U
  for _ in 0..<120000 {
    state = state ^ (state << 13)
    state = state ^ (state >> 17)
    state = state ^ (state << 5)
    data.write_byte((65U + state % 26U).to_byte())
  }
  let plain = data.to_bytes()
  let document = @utf8.decode(plain)
  let sent : Array[Bytes] = []
  let conn = Conn::new(read=_ => None, write=wire => sent.push(wire))
  conn.enable_deflate(config={ server_no_context_takeover: true, })
  assert_eq(conn.try_send_text_compressed(document), Sent)
  assert_eq(sent.length(), 2)
  let a = read_sent_data_frame(sent[0])
  let b = read_sent_data_frame(sent[1])
  assert_eq(a.opcode, Text)
  assert_false(a.fin)
  assert_true(a.rsv1)
  assert_eq(a.payload.length(), 64 * 1024)
  assert_eq(b.opcode, Continuation)
  assert_true(b.fin)
  assert_false(b.rsv1)
  let compressed = a.payload + b.payload
  assert_eq(
    decompress_message(compressed[:], max_out=plain.length()),
    Some(plain),
  )
}

///|
async test "a pending server message finishes before Close and waiting data is refused" {
  let sent : Array[Bytes] = []
  let first_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let continue_write : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let close_queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let ping_queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(read=_ => None, write=async fn(wire) {
    sent.push(wire)
    if sent.length() == 1 {
      first_write.put(())
      continue_write.get()
    }
  })
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let sending = group.spawn(() => conn.try_send_binary(attachment[:]))
      first_write.get()
      let closing = group.spawn(async fn() {
        close_queued.put(())
        conn.close()
      })
      close_queued.get()
      @async.pause()
      // Waiting for the owned writer is not a sent Close.
      assert_eq(conn.state(), Open)
      let waiting = group.spawn(async fn() {
        queued.put(())
        conn.try_send_text("queued")
      })
      queued.get()
      let ping = group.spawn(async fn() {
        ping_queued.put(())
        conn.ping()
      })
      ping_queued.get()
      @async.pause()
      continue_write.put(())
      assert_eq(sending.wait(), Sent)
      closing.wait()
      assert_eq(waiting.wait(), Disconnected)
      ping.wait()
      assert_eq(conn.try_send_text("late"), Disconnected)
    })
  })
  assert_eq(conn.state(), Closing)
  assert_eq(sent.length(), 3)
  let a = read_sent_data_frame(sent[0])
  let b = read_sent_data_frame(sent[1])
  let close = read_sent_data_frame(sent[2])
  assert_eq(a.opcode, Binary)
  assert_false(a.fin)
  assert_eq(b.opcode, Continuation)
  assert_true(b.fin)
  assert_eq(close.opcode, Close)
  assert_eq(close.payload, b"\x03\xe8")
}

///|
async test "failure of a continuation retires the partial server message and releases its writer" {
  let sent : Array[Bytes] = []
  let conn = Conn::new(read=_ => None, write=wire => {
    if !sent.is_empty() {
      raise Failure("transport write failed")
    }
    sent.push(wire)
  })
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  assert_eq(conn.try_send_binary(attachment[:]), Disconnected)
  assert_eq(conn.state(), Closed)
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(sent.length(), 1)
  @async.with_timeout(1000, async fn() {
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
}

///|
async test "cancellation during a server continuation releases the writer and retires the message" {
  let sent : Array[Bytes] = []
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let stalled : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(read=_ => None, write=async fn(wire) {
    if !sent.is_empty() {
      started.put(())
      stalled.get()
    }
    sent.push(wire)
  })
  let attachment = Bytes::from_array(FixedArray::make(64 * 1024 + 8, b'x'))
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        conn.try_send_binary(attachment[:])
      })
      started.get()
      task.cancel()
      assert_eq(task.wait(), Disconnected) catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
    })
    conn.write_lock.acquire()
    conn.write_lock.release()
  })
  assert_eq(conn.state(), Closed)
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(sent.length(), 1)
}
