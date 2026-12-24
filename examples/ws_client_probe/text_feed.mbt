///|
/// A text-only subscriber can decline a valid binary delivery without claiming
/// the subscription was completed successfully.
async fn read_text_feed(port : UInt16) -> Unit {
  let session = @ws.ClientSession::connect(
    "127.0.0.1",
    port~,
    target="/notices",
    timeout_ms=2000,
  )
  defer session.abort()
  session.send_text("subscribe")
  guard session.recv() is Some(delivery) else { fail("expected a delivery") }
  guard delivery.opcode is @ws.Binary else { fail("expected binary data") }
  assert_eq(delivery.bytes(), b"\x00\xff")
  session.close_with(code=1003, reason="仅接收文本")
  guard session.peer_close() is Some(reply) else {
    fail("expected a close reply")
  }
  assert_eq(reply.code, Some(1003))
  assert_eq(reply.reason, "仅接收文本")
}
