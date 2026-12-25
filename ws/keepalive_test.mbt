///|
/// Keepalive liveness (RFC 6455 §5.5.2–§5.5.3).
///
/// The Ping carries a sequence number and only the Pong that echoes it proves
/// the peer is alive. A keepalive loop exits once the close handshake starts,
/// instead of spinning until some other flag changes.

///|
struct KaQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn KaQueue::new(frames : Array[Bytes]) -> KaQueue {
  { incoming: frames, sent: @buffer.Buffer(), }
}

///|
fn KaQueue::pop(self : KaQueue) -> Bytes? {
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
fn ka_conn(q : KaQueue) -> Conn {
  Conn::new(
    read=async fn(_max) {
      @async.pause()
      q.pop()
    },
    write=async fn(data) {
      @async.pause()
      q.sent.write_bytesview(data)
    },
  )
}

///|
fn ka_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask=b"\x01\x02\x03\x04",
  )
}

///|
/// The first Ping frame written to `q`.
fn first_ping(q : KaQueue) -> Frame? {
  let data = q.sent.to_bytes()
  let mut pos = 0
  while pos < data.length() {
    let step = decode(data[pos:], is_client=false) catch { _ => break }
    match step {
      Decoded::NeedMore => break
      Decoded::Frame(f, used) => {
        if f.opcode is Ping {
          return Some(f)
        }
        pos = pos + used
      }
    }
  }
  None
}

///|
async test "ping carries a sequence number" {
  let q = KaQueue::new([])
  let conn = ka_conn(q)
  conn.ping()
  // RFC 6455 §5.5.2: the application data is free-form; Shanhai uses a 4-byte
  // big-endian sequence so a Pong can be matched to the Ping it answers.
  let ping = match first_ping(q) {
    Some(f) => f
    None => fail("expected a ping")
  }
  assert_eq(ping.payload.length(), 4)
  assert_eq(ping.payload, b"\x00\x00\x00\x01")
  let first_len = q.sent.to_bytes().length()
  conn.ping()
  let second = match decode(q.sent.to_bytes()[first_len:], is_client=false) {
    Decoded::Frame(f, _) => f
    Decoded::NeedMore => fail("expected a second ping")
  }
  assert_eq(second.payload, b"\x00\x00\x00\x02")
}

///|
async test "only a matching pong keeps the connection alive" {
  // The peer answers with a Pong carrying an unrelated payload: it must not
  // count as an answer, so the keepalive loop still fails the connection.
  let q = KaQueue::new([ka_frame(Pong, b"\x00\x00\x00\x63")])
  let conn = ka_conn(q)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => ignore(conn.recv()) catch { _ => () })
    group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=20))
    // Timer deadlines fire in order: several 20 ms cycles run before the
    // 200 ms wait expires.
    @async.sleep(200)
    group.return_immediately()
  })
  // A 1001 close must have been written.
  let data = q.sent.to_bytes()
  let mut pos = 0
  let mut saw_1001 = false
  while pos < data.length() {
    let step = decode(data[pos:], is_client=false) catch { _ => break }
    match step {
      Decoded::NeedMore => break
      Decoded::Frame(f, used) => {
        if f.opcode is Close && f.payload.length() >= 2 {
          let code = (f.payload[0].to_uint().reinterpret_as_int() << 8) |
            f.payload[1].to_uint().reinterpret_as_int()
          if code == 1001 {
            saw_1001 = true
          }
        }
        pos = pos + used
      }
    }
  }
  assert_true(saw_1001)
}

///|
async test "a matching pong clears the outstanding ping" {
  // The first Ping's sequence is 1, so the answer is the Pong that echoes those
  // four bytes. Consuming it must clear the outstanding sequence; a keepalive
  // deadline then has nothing to fail on.
  let q = KaQueue::new([ka_frame(Pong, b"\x00\x00\x00\x01")])
  let conn = ka_conn(q)
  conn.ping()
  assert_eq(conn.awaiting_pong, Some(1))
  assert_true(conn.recv() is None)
  assert_eq(conn.awaiting_pong, None)
}

///|
async test "a stale pong does not clear the outstanding ping" {
  // Sequence 99 does not answer the Ping that carried sequence 1.
  let q = KaQueue::new([ka_frame(Pong, b"\x00\x00\x00\x63")])
  let conn = ka_conn(q)
  conn.ping()
  assert_true(conn.recv() is None)
  assert_eq(conn.awaiting_pong, Some(1))
}

///|
async test "keepalive exits once the handshake starts" {
  let q = KaQueue::new([])
  let conn = ka_conn(q)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=20))
    // Let the first 20 ms ping tick fire before closing.
    @async.sleep(30)
    conn.close()
    @async.sleep(100)
    // If the loop ignored the state it would keep pinging; after close it must
    // stop writing entirely (100 ms covers five 20 ms ticks).
    let before = q.sent.to_bytes().length()
    @async.sleep(100)
    assert_eq(q.sent.to_bytes().length(), before)
    group.return_immediately()
  })
  assert_eq(conn.state(), CloseState::Closing)
}

///|
async test "keepalive accepts the same Ping's Pong during the second interval" {
  let q = KaQueue::new([])
  let conn = ka_conn(q)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=100))
    @async.sleep(150)
    assert_eq(conn.state(), Open)
    guard first_ping(q) is Some(ping) else { fail("expected initial Ping") }
    assert_eq(conn.awaiting_pong, Some(1))
    // No new Ping may replace the unanswered token at the first tick.
    let first = q.sent.to_bytes()
    assert_eq(first, encode(ping))
    q.incoming.push(ka_frame(Pong, ping.payload))
    assert_true(conn.recv() is None)
    assert_eq(conn.awaiting_pong, None)
    assert_eq(conn.state(), Open)
    assert_eq(q.sent.to_bytes(), first)
    // The next tick starts a fresh liveness cycle, not indefinite idle.
    @async.sleep(100)
    let wire = q.sent.to_bytes()
    guard decode(wire[first.length():], is_client=false)
      is Decoded::Frame(next, used) else {
      fail("expected next Ping")
    }
    assert_eq(next.opcode, Ping)
    assert_eq(next.payload, b"\x00\x00\x00\x02")
    assert_eq(wire.length(), first.length() + used)
    assert_eq(conn.awaiting_pong, Some(2))
    q.incoming.push(ka_frame(Pong, next.payload))
    assert_true(conn.recv() is None)
    assert_eq(conn.awaiting_pong, None)
    conn.close()
    group.return_immediately()
  })
}

///|
async test "keepalive waits two intervals before one no-Pong Close" {
  let q = KaQueue::new([])
  let conn = ka_conn(q)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=100))
    @async.sleep(150)
    assert_eq(conn.state(), Open)
    guard first_ping(q) is Some(ping) else { fail("expected initial Ping") }
    let first = q.sent.to_bytes()
    assert_eq(first, encode(ping))
    @async.sleep(100)
    assert_eq(conn.state(), Closing)
    let wire = q.sent.to_bytes()
    guard decode(wire[first.length():], is_client=false)
      is Decoded::Frame(close, used) else {
      fail("expected Close")
    }
    assert_eq(close.opcode, Close)
    assert_eq(close.payload, b"\x03\xe9")
    assert_eq(wire.length(), first.length() + used)
    group.return_immediately()
  })
}
