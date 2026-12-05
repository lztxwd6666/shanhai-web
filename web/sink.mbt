///|
/// A streaming body sink handed to handlers that produce data over time
/// (Server-Sent Events, chunked downloads).
///
/// The trait exists so the server can supply a chunked writer while tests
/// supply an in-memory collector. `Response::stream` wraps a sink-producing
/// function; the server drives it after writing the head.
pub(open) trait BodySink {
  async fn write(self : Self, data : Bytes) -> Unit
  async fn end(self : Self) -> Unit
}

///|
/// A sink that writes into a growable buffer.
///
/// This is the implementation the test suite and any buffered consumer uses;
/// without it, `BodySink` would be a trait with no implementors and
/// `sse.Stream` would be unusable.
pub struct BufferSink {
  buffer : @buffer.Buffer
  mut ended : Bool
}

///|
pub fn BufferSink::new() -> BufferSink {
  { buffer: @buffer.Buffer(), ended: false, }
}

///|
pub fn BufferSink::bytes(self : BufferSink) -> Bytes {
  self.buffer.to_bytes()
}

///|
pub fn BufferSink::is_ended(self : BufferSink) -> Bool {
  self.ended
}

///|
pub impl BodySink for BufferSink with fn write(self, data) {
  self.buffer.write_bytesview(data)
}

///|
pub impl BodySink for BufferSink with fn end(self) {
  self.ended = true
}

///|
async test "buffer sink collects" {
  let sink = BufferSink::new()
  BodySink::write(sink, b"ab")
  BodySink::write(sink, b"cd")
  BodySink::end(sink)
  assert_eq(sink.bytes(), b"abcd")
  assert_true(sink.is_ended())
}
