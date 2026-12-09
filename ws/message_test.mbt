///|
/// `Message` accessors: the documented handler shape is
/// `conn.send_text("echo: " + message.text())`, so `text()` must exist and must
/// not silently mangle a binary payload. `bytes()` is the opcode-independent
/// accessor.

///|
struct MsgQueue {
  mut incoming : Array[Bytes]
  sent : @buffer.Buffer
}

///|
fn MsgQueue::new(frames : Array[Bytes]) -> MsgQueue {
  { incoming: frames, sent: @buffer.Buffer(), }
}

///|
fn MsgQueue::pop(self : MsgQueue) -> Bytes? {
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
fn msg_conn(q : MsgQueue) -> Conn {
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
/// A masked frame with the given opcode and payload, as a client sends it.
fn msg_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask=b"\x01\x02\x03\x04",
  )
}

///|
async test "text() returns the UTF-8 text of a text message" {
  let q = MsgQueue::new([msg_frame(Text, @utf8.encode("héllo"))])
  let conn = msg_conn(q)
  let msg = match conn.recv() {
    Some(m) => m
    None => fail("expected a message")
  }
  assert_eq(msg.text(), Some("héllo"))
  assert_eq(msg.bytes(), @utf8.encode("héllo"))
}

///|
async test "bytes() returns the payload of a binary message unchanged" {
  // 0xFF is not valid UTF-8; a binary payload must round-trip byte-for-byte.
  let q = MsgQueue::new([msg_frame(Binary, b"\xff\x00\xfe")])
  let conn = msg_conn(q)
  let msg = match conn.recv() {
    Some(m) => m
    None => fail("expected a message")
  }
  assert_eq(msg.bytes(), b"\xff\x00\xfe")
}

///|
test "text() is None for invalid UTF-8" {
  // Construct the message directly: `recv` rejects an invalid Text message with
  // 1007 before it can be delivered, but `text()` is a public accessor and must
  // still report the payload honestly.
  let msg : Message = {
    opcode: Binary,
    payload: b"\xff\xfe",
    compressed: false,
  }
  assert_eq(msg.text(), None)
  assert_eq(msg.bytes(), b"\xff\xfe")
}

///|
test "text() accepts multi-byte and empty payloads" {
  let empty : Message = { opcode: Text, payload: b"", compressed: false }
  assert_eq(empty.text(), Some(""))
  let astral : Message = {
    opcode: Text,
    payload: @utf8.encode("𝄞"),
    compressed: false,
  }
  assert_eq(astral.text(), Some("𝄞"))
}

///|
/// The shape of the documented handler, compiled for real: `validate`, `accept`
/// and `message.text()` all line up. `App::get` requires a handler that returns
/// a response, which is exactly what the doc shows.
test "the documented handler shape type-checks" {
  let handler : @web.Handler = fn(req) {
    let key = @ws.validate(req) catch {
      _ => return @web.Response::text("bad").status(400)
    }
    let deflate = @ws.negotiate(req)
    @ws.accept(req, key, deflate?=deflate, async fn(conn) {
      while conn.recv() is Some(message) {
        let text = message.text().unwrap_or("")
        conn.send_text("echo: " + text)
      }
    })
  }
  let app = @web.App::new()
  let app = app.get("/chat", handler) catch { _ => fail("route rejected") }
  assert_eq(app.route_count(), 1)
}
