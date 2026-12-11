///|
/// The sized sink enforces the promise the head made. A body that is not
/// exactly `declared` bytes is a framing violation: the peer counts bytes, and
/// a body that does not match the count cannot be recovered from.
async test "a sized sink writes exactly the declared length" {
  let scripted = ScriptedTransport::new(b"")
  let transport : &Transport = scripted
  let sink = SizedSink::new(transport, 5L)
  @web.BodySink::write(sink, b"hello")
  @web.BodySink::end(sink)
  assert_eq(sink.written, 5L)
  assert_false(sink.failed)
  assert_eq(scripted.written(), b"hello")
}

///|
/// Bytes past the declared length are dropped: the peer would count them
/// against a body that is already complete.
async test "a sized sink truncates a body past its declared length" {
  let scripted = ScriptedTransport::new(b"")
  let transport : &Transport = scripted
  let sink = SizedSink::new(transport, 5L)
  @web.BodySink::write(sink, b"hello world")
  @web.BodySink::end(sink)
  assert_eq(sink.written, 5L)
  assert_true(sink.failed)
  assert_eq(scripted.written(), b"hello")
}

///|
/// A body that stops short of the declared length is recorded by the byte
/// count; the driver compares it with the declaration and closes the
/// connection.
async test "a sized sink records a body that came up short" {
  let scripted = ScriptedTransport::new(b"")
  let transport : &Transport = scripted
  let sink = SizedSink::new(transport, 5L)
  @web.BodySink::write(sink, b"hell")
  @web.BodySink::end(sink)
  assert_eq(sink.written, 4L)
  assert_false(sink.failed)
  assert_eq(scripted.written(), b"hell")
}
