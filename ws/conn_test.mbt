///|
/// Drive `Conn` over an in-memory frame queue.
struct FrameQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn FrameQueue::new(frames : Array[Bytes]) -> FrameQueue {
  { incoming: frames, sent: @buffer.Buffer(), }
}

///|
fn pop_frame(queue : FrameQueue) -> Bytes? {
  if queue.incoming.is_empty() {
    return None
  }
  let out = []
  for i in 1..<queue.incoming.length() {
    out.push(queue.incoming[i])
  }
  let head = queue.incoming[0]
  queue.incoming = out
  Some(head)
}

///|
fn collect_writes(queue : FrameQueue, data : Bytes) -> Unit {
  queue.sent.write_bytesview(data)
}

///|
/// A masked text frame, as a client sends it.
fn text_frame(text : String) -> Bytes {
  let f : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: @utf8.encode(text),
  }
  encode(f, mask=b"\x01\x02\x03\x04")
}

///|
async test "receives a text message" {
  let q = FrameQueue::new([text_frame("hello")])
  let conn = Conn::new(
    read=async fn(_max_len) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  let msg = conn.recv() catch { _ => fail("recv failed") }
  match msg {
    Some(m) => {
      assert_eq(m.opcode, Text)
      assert_eq(@utf8.decode_lossy(m.payload), "hello")
    }
    None => fail("expected a message")
  }
}

///|
async test "pings are answered internally" {
  let ping : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload: b"",
  }
  let q = FrameQueue::new([
    encode(ping, mask=b"\x01\x02\x03\x04"),
    text_frame("after"),
  ])
  let conn = Conn::new(
    read=async fn(_max_len) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  let msg = conn.recv() catch { _ => fail("recv failed") }
  match msg {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "after")
    None => fail("expected a message")
  }
  // The pong must have been written.
  let sent = q.sent.to_bytes()
  assert_true(sent.length() > 0)
  match decode(sent, is_client=false) {
    Decoded::Frame(f, _) => assert_eq(f.opcode, Pong)
    Decoded::NeedMore => fail("expected pong")
  }
}

///|
async test "close frame ends the connection" {
  let close : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Close,
    payload: b"\x03\xe8",
  }
  let q = FrameQueue::new([encode(close, mask=b"\x01\x02\x03\x04")])
  let conn = Conn::new(
    read=async fn(_max_len) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  let msg = conn.recv() catch { _ => fail("recv failed") }
  assert_true(msg is None)
}

///|
async test "sending text writes a masked-free frame" {
  let q = FrameQueue::new([])
  let conn = Conn::new(
    read=async fn(_max_len) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  conn.send_text("out") catch {
    _ => fail("send failed")
  }
  match decode(q.sent.to_bytes(), is_client=false) {
    Decoded::Frame(f, _) => {
      assert_eq(f.opcode, Text)
      assert_eq(f.payload, b"out")
    }
    Decoded::NeedMore => fail("expected frame")
  }
}

///|
async test "fragmented messages assemble" {
  let first : Frame = {
    fin: false,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"hel",
  }
  let second : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Continuation,
    payload: b"lo",
  }
  let q = FrameQueue::new([
    encode(first, mask=b"\x01\x02\x03\x04"),
    encode(second, mask=b"\x01\x02\x03\x04"),
  ])
  let conn = Conn::new(
    read=async fn(_max_len) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  let msg = conn.recv() catch { _ => fail("recv failed") }
  match msg {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "hello")
    None => fail("expected message")
  }
}

///|
async test "fragmented messages are capped" {
  let first : Frame = {
    fin: false,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: Bytes::from_array(FixedArray::make(64, b'a')),
  }
  let second : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Continuation,
    payload: Bytes::from_array(FixedArray::make(64, b'b')),
  }
  let q = FrameQueue::new([
    encode(first, mask=b"\x01\x02\x03\x04"),
    encode(second, mask=b"\x01\x02\x03\x04"),
  ])
  let conn = Conn::new(
    read=async fn(_max) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
    max_message=100,
  )
  let failed = try {
    ignore(conn.recv())
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
async test "a stray continuation is rejected" {
  let stray : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Continuation,
    payload: b"x",
  }
  let q = FrameQueue::new([encode(stray, mask=b"\x01\x02\x03\x04")])
  let conn = Conn::new(
    read=async fn(_max) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  let failed = try {
    ignore(conn.recv())
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
/// Keepalive pings the peer, and closes with 1001 when no Pong comes back.
async test "keepalive closes a silent peer" {
  let q : FrameQueue = FrameQueue::new([])
  let conn = Conn::new(
    read=async fn(_max) {
      @async.pause()
      pop_frame(q)
    },
    write=async fn(data) {
      @async.pause()
      collect_writes(q, data)
    },
  )
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=20))
    // Timer deadlines fire in order: the 20 ms ticks run repeatedly before
    // the 200 ms wait expires.
    @async.sleep(200)
    group.return_immediately()
  })
  let sent = q.sent.to_bytes()
  assert_true(sent.length() > 0)
  let mut pos = 0
  let mut saw_ping = false
  let mut saw_1001 = false
  while pos < sent.length() {
    let step = decode(sent[pos:], is_client=false) catch { _ => break }
    match step {
      Decoded::NeedMore => break
      Decoded::Frame(f, used) => {
        if f.opcode is Ping {
          saw_ping = true
        }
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
  assert_true(saw_ping)
  assert_true(saw_1001)
}
