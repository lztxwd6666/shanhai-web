///|
/// RFC 6455 gaps: text-frame UTF-8 and close-frame validation.
///
/// §5.6: an endpoint receiving a Text message that is not valid UTF-8 MUST fail
/// the WebSocket connection (close 1007). §7.1.6: a close frame's reason must be
/// valid UTF-8, and codes 1005/1006/1015 are reserved for local use and MUST NOT
/// appear on the wire.

///|
struct GapQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn GapQueue::new(frames : Array[Bytes]) -> GapQueue {
  { incoming: frames, sent: @buffer.Buffer(), }
}

///|
fn GapQueue::pop(self : GapQueue) -> Bytes? {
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
fn masked_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    {
      fin: true,
      rsv1: false,
      rsv2: false,
      rsv3: false,
      opcode,
      payload,
    },
    mask=b"\x01\x02\x03\x04",
  )
}

///|
fn gap_conn(q : GapQueue) -> Conn {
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
/// The close code carried by the last frame written to `q`, or -1 if none.
fn close_code_sent(q : GapQueue) -> Int32 raise {
  let sent = q.sent.to_bytes()
  let out = match decode(sent, is_client=false) {
    Decoded::Frame(f, _) => f
    Decoded::NeedMore => return -1
  }
  if out.opcode != Close || out.payload.length() < 2 {
    return -1
  }
  (out.payload[0].to_uint().reinterpret_as_int() << 8) |
  out.payload[1].to_uint().reinterpret_as_int()
}

///|
async test "invalid UTF-8 in a text frame fails the connection with 1007" {
  // 0xFF is never a valid UTF-8 byte.
  let q = GapQueue::new([masked_frame(Text, b"\xff\xfe")])
  let conn = gap_conn(q)
  ignore(conn.recv()) catch {
    _ => ()
  }
  assert_eq(close_code_sent(q), 1007)
}

///|
async test "valid UTF-8 in a text frame is delivered" {
  // A multi-byte code point (é = C3 A9) must pass the same check.
  let q = GapQueue::new([masked_frame(Text, b"\xc3\xa9")])
  let conn = gap_conn(q)
  let msg = conn.recv() catch { _ => fail("recv") }
  match msg {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "é")
    None => fail("expected a message")
  }
}

///|
async test "binary frames are not UTF-8 validated" {
  let q = GapQueue::new([masked_frame(Binary, b"\xff\xfe")])
  let conn = gap_conn(q)
  let msg = conn.recv() catch { _ => fail("recv") }
  match msg {
    Some(m) => assert_eq(m.opcode, Binary)
    None => fail("expected a message")
  }
}

///|
async test "a close frame with a UTF-8-invalid reason is a protocol error" {
  // Code 1000 (normal) with a bad reason must be answered with 1002, not echoed.
  let payload = b"\x03\xe8\xff\xfe"
  let q = GapQueue::new([masked_frame(Close, payload)])
  let conn = gap_conn(q)
  ignore(conn.recv()) catch {
    _ => ()
  }
  assert_eq(close_code_sent(q), 1002)
}

///|
async test "a close frame with a 1-byte payload is a protocol error" {
  let q = GapQueue::new([masked_frame(Close, b"\x03")])
  let conn = gap_conn(q)
  ignore(conn.recv()) catch {
    _ => ()
  }
  assert_eq(close_code_sent(q), 1002)
}

///|
async test "a close frame carrying 1006 is rejected" {
  // 1006 (abnormal closure) is reserved for local use, never sent on the wire.
  let q = GapQueue::new([masked_frame(Close, b"\x03\xee")])
  let conn = gap_conn(q)
  ignore(conn.recv()) catch {
    _ => ()
  }
  assert_eq(close_code_sent(q), 1002)
}

///|
async test "a normal close frame is echoed with the same code" {
  let q = GapQueue::new([masked_frame(Close, b"\x03\xe8")])
  let conn = gap_conn(q)
  let msg = conn.recv() catch { _ => fail("recv") }
  assert_true(msg is None)
  assert_eq(close_code_sent(q), 1000)
}

///|
async test "an empty close frame is accepted" {
  let q = GapQueue::new([masked_frame(Close, b"")])
  let conn = gap_conn(q)
  let msg = conn.recv() catch { _ => fail("recv") }
  assert_true(msg is None)
}
