///|
/// A book-notice subscriber accepts one text preview of at most 24 UTF-8 bytes.
/// Its application rules run after the transport delivers a complete message.
async fn read_text_feed(port : UInt16) -> Unit {
  let session = @ws.ClientSession::connect(
    "127.0.0.1",
    port~,
    target="/notices",
    timeout_ms=2000,
  )
  defer session.abort()
  session.send_text("subscribe books")
  guard session.recv() is Some(delivery) else { fail("expected a delivery") }
  let (code, reason) : (Int32, String) = if delivery.opcode is @ws.Binary {
    (1003, "仅接收文本")
  } else if delivery.bytes().length() > 24 {
    (1009, "通知超长")
  } else {
    guard delivery.text() is Some(text) else { fail("expected valid text") }
    if text.has_prefix("books: ") {
      session.send_text("shown")
      (1000, "")
    } else {
      (1008, "订阅不匹配")
    }
  }
  session.close_with(code~, reason~)
  guard session.peer_close() is Some(reply) else {
    fail("expected a close reply")
  }
  assert_eq(reply.code, Some(code))
  assert_eq(reply.reason, reason)
}
