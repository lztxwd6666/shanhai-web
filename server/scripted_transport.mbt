///|
/// A transport that hands out one fixed byte sequence and records writes.
///
/// The in-process seam for driver tests: build one, wrap it in `Connection`,
/// and drive `serve_connection` without a socket. Reads come from the single
/// input segment; once it is exhausted, `read_some` returns `None` (EOF).
///
/// Because `read_some` never blocks, this type covers byte-level protocol
/// behaviour and the head/body limits, but not the head, idle, or body
/// timeouts, connection-count limits, or port handling: those need a blocking
/// transport or a real socket.
pub struct ScriptedTransport {
  priv input : Bytes
  priv mut pos : Int32
  priv output : @buffer.Buffer
  priv mut closed : Bool
}

///|
/// Build a transport over one input segment. The segment is consumed in order
/// and then reports end of stream.
pub fn ScriptedTransport::new(input : Bytes) -> ScriptedTransport {
  { input, pos: 0, output: @buffer.Buffer(), closed: false, }
}

///|
/// The bytes written so far. Returns a snapshot; the buffer is not cleared, so
/// repeated calls keep returning the accumulated bytes.
pub fn ScriptedTransport::written(self : ScriptedTransport) -> Bytes {
  self.output.to_bytes()
}

///|
/// Whether `close` has been called.
pub fn ScriptedTransport::is_closed(self : ScriptedTransport) -> Bool {
  self.closed
}

///|
/// Read at most `max_len` bytes from the input segment, or `None` at end of
/// stream. A non-positive `max_len` returns `Some(b"")` without consuming
/// anything, so the next call resumes from the same position.
pub impl Transport for ScriptedTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for ScriptedTransport with fn read_some(self, max_len~) {
  let remaining = self.input.length() - self.pos
  if remaining <= 0 {
    return None
  }
  if max_len <= 0 {
    return Some(b"")
  }
  let take = if remaining < max_len { remaining } else { max_len }
  let out = self.input[self.pos:self.pos + take].to_owned()
  self.pos = self.pos + take
  Some(out)
}

///|
pub impl Transport for ScriptedTransport with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for ScriptedTransport with fn close(self) {
  self.closed = true
}
