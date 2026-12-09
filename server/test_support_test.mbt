///|
/// A scripted transport: hands out a fixed byte sequence, records writes.
struct ScriptedTransport {
  input : @buffer.Buffer
  mut pos : Int32
  output : @buffer.Buffer
  mut closed : Bool
}

///|
fn ScriptedTransport::new(input : Bytes) -> ScriptedTransport {
  {
    input: @buffer.from_bytes(input),
    pos: 0,
    output: @buffer.Buffer(),
    closed: false,
  }
}

///|
pub impl Transport for ScriptedTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for ScriptedTransport with fn read_some(self, max_len~) {
  let remaining = self.input.length() - self.pos
  if remaining <= 0 {
    return None
  }
  let take = if remaining < max_len { remaining } else { max_len }
  let out = self.input.to_bytes()[self.pos:self.pos + take].to_owned()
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
