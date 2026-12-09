///|
/// RFC 6455 §7.4.1: a protocol error must close the connection with 1002, and a
/// message that exceeds the size limit must close with 1009. Every frame the
/// codec can reject maps to a close code; none of them may end as a normal 1000.
///
/// These tests drive `recv` over an in-memory queue and decode the frame the
/// connection wrote, so they assert the exact bytes on the wire.

///|
struct CodeQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn CodeQueue::new(frames : Array[Bytes]) -> CodeQueue {
  { incoming: frames, sent: @buffer.Buffer(), }
}

///|
fn CodeQueue::pop(self : CodeQueue) -> Bytes? {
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
/// The close code of the first frame written to `q`, or -1 when the first frame
/// is not a close frame.
fn first_close_code(q : CodeQueue) -> Int32 raise {
  let sent = q.sent.to_bytes()
  if sent.length() == 0 {
    return -1
  }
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
/// Feed `frame` to a fresh connection and return the close code it answered
/// with. `recv` is expected to fail; a normal return is a test failure because
/// the connection must not keep running after a protocol error.
async fn close_code_for(
  frame : Bytes,
  max_message~ : Int32 = 4 * 1024 * 1024,
) -> Int32 raise {
  let q = CodeQueue::new([frame])
  let conn = Conn::new(
    read=async fn(_max) {
      @async.pause()
      q.pop()
    },
    write=async fn(data) {
      @async.pause()
      q.sent.write_bytesview(data)
    },
    max_message~,
  )
  let raised = try {
    ignore(conn.recv())
    false
  } catch {
    _ => true
  }
  assert_true(raised, msg="recv must raise on a protocol error")
  first_close_code(q)
}

///|
/// A client frame with an arbitrary first byte (so RSV bits and opcode can be
/// set) and a masked payload.
fn raw_client_frame(b0 : Int32, payload : Bytes) -> Bytes {
  let out = @buffer.Buffer()
  out.write_byte(b0.to_byte())
  out.write_byte((0x80 | payload.length()).to_byte())
  let mask = b"\x01\x02\x03\x04"
  out.write_bytesview(mask)
  for i in 0..<payload.length() {
    out.write_byte((payload[i].to_int() ^ mask[i % 4].to_int()).to_byte())
  }
  out.to_bytes()
}

///|
async test "an unknown opcode closes with 1002" {
  // Opcode 0x3 is not assigned by RFC 6455.
  assert_eq(close_code_for(raw_client_frame(0x83, b"")), 1002)
}

///|
async test "a reserved control opcode closes with 1002" {
  // 0xB is a reserved control opcode; 0x3..0x7 and 0xB..0xF are all unassigned.
  assert_eq(close_code_for(raw_client_frame(0x8B, b"")), 1002)
}

///|
async test "RSV2 set closes with 1002" {
  // RSV1 is permessage-deflate; RSV2 has no negotiated extension here.
  assert_eq(close_code_for(raw_client_frame(0xA1, b"x")), 1002)
}

///|
async test "RSV3 set closes with 1002" {
  assert_eq(close_code_for(raw_client_frame(0x91, b"x")), 1002)
}

///|
async test "an over-limit control frame closes with 1002" {
  // A control frame longer than 125 bytes is a protocol error.
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload: Bytes::from_array(FixedArray::make(126, b'x')),
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1002)
}

///|
async test "a fragmented control frame closes with 1002" {
  let frame : Frame = {
    fin: false,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Ping,
    payload: b"",
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1002)
}

///|
async test "a frame over the payload limit closes with 1009" {
  // The default payload cap is 64 KiB; one byte over is enough to know the
  // message is too big (1009), and the whole payload does not need to arrive.
  let payload = Bytes::from_array(FixedArray::make(64 * 1024 + 1, b'x'))
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Binary,
    payload,
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1009)
}

///|
async test "a fragmented message over max_message closes with 1009" {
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
  let q = CodeQueue::new([
    encode(first, mask=b"\x01\x02\x03\x04"),
    encode(second, mask=b"\x01\x02\x03\x04"),
  ])
  let conn = Conn::new(
    read=async fn(_max) {
      @async.pause()
      q.pop()
    },
    write=async fn(data) {
      @async.pause()
      q.sent.write_bytesview(data)
    },
    max_message=100,
  )
  let raised = try {
    ignore(conn.recv())
    false
  } catch {
    _ => true
  }
  assert_true(raised)
  assert_eq(first_close_code(q), 1009)
}

///|
async test "a text frame that is not UTF-8 closes with 1007" {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"\xff\xfe",
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1007)
}

///|
async test "a stray continuation closes with 1002" {
  let frame : Frame = {
    fin: true,
    rsv1: false,
    rsv2: false,
    rsv3: false,
    opcode: Continuation,
    payload: b"x",
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1002)
}

///|
async test "RSV1 without permessage-deflate closes with 1002" {
  let frame : Frame = {
    fin: true,
    rsv1: true,
    rsv2: false,
    rsv3: false,
    opcode: Text,
    payload: b"x",
  }
  let encoded = encode(frame, mask=b"\x01\x02\x03\x04")
  assert_eq(close_code_for(encoded), 1002)
}
