///|
/// `recv` must not discard bytes that followed the message it returns. A
/// client commonly coalesces frames into one TCP segment; a second message (or
/// the next fragment's header) read in the same chunk has to survive into the
/// next `recv` call (RFC 6455 §5).

///|
struct CoalesceQueue {
  mut chunks : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn CoalesceQueue::new(chunks : Array[Bytes]) -> CoalesceQueue {
  { chunks, sent: @buffer.Buffer(), }
}

///|
fn CoalesceQueue::read(self : CoalesceQueue) -> Bytes? {
  if self.chunks.is_empty() {
    return None
  }
  let out = []
  for i in 1..<self.chunks.length() {
    out.push(self.chunks[i])
  }
  let head = self.chunks[0]
  self.chunks = out
  Some(head)
}

///|
fn coalesce_conn(q : CoalesceQueue) -> Conn {
  Conn::new(
    read=async fn(_max) {
      @async.pause()
      q.read()
    },
    write=async fn(data) {
      @async.pause()
      q.sent.write_bytesview(data)
    },
  )
}

///|
fn masked_text(text : String) -> Bytes {
  encode(
    {
      fin: true,
      rsv1: false,
      rsv2: false,
      rsv3: false,
      opcode: Text,
      payload: @utf8.encode(text),
    },
    mask=b"\x01\x02\x03\x04",
  )
}

///|
async test "two messages in one read are both delivered" {
  let q = CoalesceQueue::new([masked_text("one") + masked_text("two")])
  let conn = coalesce_conn(q)
  let first = conn.recv() catch { _ => fail("recv 1") }
  match first {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "one")
    None => fail("expected first")
  }
  let second = conn.recv() catch { _ => fail("recv 2") }
  match second {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "two")
    None => fail("expected second")
  }
}

///|
async test "a coalesced message plus a partial frame survives" {
  // The first read carries a whole message and half of the next frame.
  let whole = masked_text("one")
  let next = masked_text("two")
  let half = next.length() / 2
  let q = CoalesceQueue::new([
    whole + next[:half].to_owned(),
    next[half:].to_owned(),
  ])
  let conn = coalesce_conn(q)
  let first = conn.recv() catch { _ => fail("recv 1") }
  match first {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "one")
    None => fail("expected first")
  }
  let second = conn.recv() catch { _ => fail("recv 2") }
  match second {
    Some(m) => assert_eq(@utf8.decode_lossy(m.payload), "two")
    None => fail("expected second")
  }
}
