///|
/// Send-side reliability and close semantics.
///
/// WS6: `send_*` must not hide a transport failure. The v1 signatures stay, and
/// `try_send_*` reports the outcome the way `sse.Stream::try_send` does.
///
/// WS7: the close handshake is three states (RFC 6455 §7.1.1–§7.1.4). After a
/// local `close()` the connection is *closing* until the peer's Close arrives;
/// after that it is *closed* and every further write fails instead of vanishing.

///|
struct SendQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
  /// When set, every write raises, modelling a peer that went away.
  mut broken : Bool
}

///|
fn SendQueue::new(frames : Array[Bytes]) -> SendQueue {
  { incoming: frames, sent: @buffer.Buffer(), broken: false, }
}

///|
fn SendQueue::pop(self : SendQueue) -> Bytes? {
  if self.incoming.is_empty() {
    return None
  }
  let out = []
  for i in 1..<self.incoming.length() {
    out.push(self.incoming[i])
  }
  let head = self.incoming[0]
  self.incoming = out
  Some(head)
}

///|
fn send_conn(q : SendQueue) -> Conn {
  Conn::new(
    read=async fn(_max) {
      @async.pause()
      q.pop()
    },
    write=async fn(data) {
      @async.pause()
      if q.broken {
        raise Failure("transport write failed")
      }
      q.sent.write_bytesview(data)
    },
  )
}

///|
/// All frames written to `q`, decoded.
fn sent_frames(q : SendQueue) -> Array[Frame] {
  let out = []
  let data = q.sent.to_bytes()
  let mut pos = 0
  while pos < data.length() {
    let step = decode(data[pos:], is_client=false) catch { _ => break }
    match step {
      Decoded::NeedMore => break
      Decoded::Frame(f, used) => {
        out.push(f)
        pos = pos + used
      }
    }
  }
  out
}

///|
fn send_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask=b"\x01\x02\x03\x04",
  )
}

///|
async test "try_send_text reports Sent when the transport accepts" {
  let q = SendQueue::new([])
  let conn = send_conn(q)
  assert_eq(conn.try_send_text("out"), SendOutcome::Sent)
  let frames = sent_frames(q)
  assert_eq(frames.length(), 1)
  assert_eq(frames[0].opcode, Text)
  assert_eq(frames[0].payload, b"out")
}

///|
async test "try_send_binary reports Sent when the transport accepts" {
  let q = SendQueue::new([])
  let conn = send_conn(q)
  assert_eq(conn.try_send_binary(b"\x00\x01"), SendOutcome::Sent)
  let frames = sent_frames(q)
  assert_eq(frames[0].opcode, Binary)
  assert_eq(frames[0].payload, b"\x00\x01")
}

///|
async test "try_send_text reports Disconnected when the transport raises" {
  let q = SendQueue::new([])
  q.broken = true
  let conn = send_conn(q)
  assert_eq(conn.try_send_text("out"), SendOutcome::Disconnected)
}

///|
async test "try_send_binary reports Disconnected when the transport raises" {
  let q = SendQueue::new([])
  q.broken = true
  let conn = send_conn(q)
  assert_eq(conn.try_send_binary(b"x"), SendOutcome::Disconnected)
}

///|
async test "send_text keeps the Unit signature and does not raise" {
  let q = SendQueue::new([])
  q.broken = true
  let conn = send_conn(q)
  // v1 compatibility: a handler written against the old API keeps compiling and
  // does not start raising.
  conn.send_text("out")
}

///|
async test "try_send_text after a local close reports Disconnected" {
  // After `close()` the endpoint must not send data frames (RFC 6455 §5.5.1).
  let q = SendQueue::new([])
  let conn = send_conn(q)
  conn.close()
  assert_eq(conn.try_send_text("late"), SendOutcome::Disconnected)
}

///|
async test "try_send_text after the peer close reports Disconnected" {
  let q = SendQueue::new([send_frame(Close, b"\x03\xe8")])
  let conn = send_conn(q)
  assert_true(conn.recv() is None)
  assert_eq(conn.try_send_text("late"), SendOutcome::Disconnected)
}

///|
async test "close enters closing and sends 1000" {
  let q = SendQueue::new([])
  let conn = send_conn(q)
  assert_eq(conn.state(), CloseState::Open)
  conn.close()
  // The handshake is not finished until the peer answers; the endpoint is
  // closing, not closed.
  assert_eq(conn.state(), CloseState::Closing)
  let frames = sent_frames(q)
  assert_eq(frames.length(), 1)
  assert_eq(frames[0].opcode, Close)
  assert_eq(frames[0].payload, b"\x03\xe8")
}

///|
async test "close is idempotent" {
  let q = SendQueue::new([])
  let conn = send_conn(q)
  conn.close()
  conn.close()
  assert_eq(conn.state(), CloseState::Closing)
  assert_eq(sent_frames(q).length(), 1)
}

///|
async test "the peer's close finishes the handshake" {
  let q = SendQueue::new([send_frame(Close, b"\x03\xe8")])
  let conn = send_conn(q)
  conn.close()
  // The peer answers with its own Close: `recv` consumes it and the connection
  // becomes closed.
  assert_true(conn.recv() is None)
  assert_eq(conn.state(), CloseState::Closed)
  let frames = sent_frames(q)
  assert_eq(frames.length(), 1)
  assert_eq(frames[0].opcode, Close)
  assert_eq(frames[0].payload, b"\x03\xe8")
}

///|
async test "a closing connection does not send another Close for the peer code" {
  // RFC 6455 §5.5.1: reply only if this endpoint has not already sent a
  // Close. Simultaneous closure can yield different codes at each endpoint.
  // The local Close 1000 remains the only outgoing Close after the peer
  // independently sends 1001.
  let q = SendQueue::new([send_frame(Close, b"\x03\xe9")])
  let conn = send_conn(q)
  conn.close()
  assert_true(conn.recv() is None)
  assert_eq(conn.state(), CloseState::Closed)
  let frames = sent_frames(q)
  assert_eq(frames.length(), 1)
  assert_eq(frames[0].opcode, Close)
  assert_eq(frames[0].payload, b"\x03\xe8")
}

///|
async test "recv on a closed connection returns None and never repeats the peer echo" {
  let q = SendQueue::new([send_frame(Close, b"\x03\xe8done")])
  let conn = send_conn(q)
  assert_true(conn.recv() is None)
  assert_eq(conn.state(), CloseState::Closed)
  assert_true(conn.recv() is None)
  conn.close()
  let frames = sent_frames(q)
  assert_eq(frames.length(), 1)
  assert_eq(frames[0].opcode, Close)
  assert_eq(frames[0].payload, b"\x03\xe8done")
}

///|
async test "a failed write of Close retires the transport" {
  // RFC close state: an attempted but failed transport write is abnormal
  // retirement, not a successful local Close awaiting a peer reply.
  let q = SendQueue::new([])
  q.broken = true
  let conn = send_conn(q)
  conn.close()
  assert_eq(conn.state(), CloseState::Closed)
  assert_eq(conn.try_send_text("late"), Disconnected)
  assert_eq(sent_frames(q).length(), 0)
}

///|
async test "data frames are refused while closing" {
  let q = SendQueue::new([])
  let conn = send_conn(q)
  conn.close()
  let before = q.sent.to_bytes().length()
  assert_eq(conn.try_send_binary(b"x"), SendOutcome::Disconnected)
  assert_eq(q.sent.to_bytes().length(), before)
}

///|
async test "local close does not duplicate a peer echo while its write waits" {
  let sent = []
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let permit : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let conn = Conn::new(read=_ => Some(send_frame(Close, b"\x03\xe8done")), write=async fn(
    data,
  ) {
    started.put(())
    permit.get()
    sent.push(data)
  })
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let reading = group.spawn(no_wait=true, () => conn.recv())
      started.get()
      assert_eq(conn.state(), CloseState::Closing)
      conn.close()
      permit.put(())
      assert_true(reading.wait() is None)
    })
  })
  assert_eq(conn.state(), CloseState::Closed)
  assert_eq(sent.length(), 1)
  guard decode(sent[0][:], is_client=false) is Decoded::Frame(reply, _) else {
    fail("expected one complete Close reply")
  }
  assert_eq(reply.opcode, Close)
  assert_eq(reply.payload, b"\x03\xe8done")
}
