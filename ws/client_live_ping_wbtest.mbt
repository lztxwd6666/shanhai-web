///|
async test "live owned WS Ping preserves ready messages and fragments" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_PING_PORT") is Some(value) else {
    return
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WS Ping port") }
  let session = ClientSession::connect(
    "127.0.0.1",
    port=port.to_uint16(),
    timeout_ms=2000,
  )
  defer session.abort()
  session.send_text("start")
  guard session.recv() is Some(ready) else { fail("expected readiness") }
  assert_eq(ready.opcode, Text)
  assert_eq(ready.payload, b"armed")
  assert_true(session.ping())
  session.send_text("finish")
  for payload in [b"queued first", b"queued second", b"green tea"] {
    guard session.recv() is Some(message) else { fail("expected message") }
    assert_eq(message.opcode, Text)
    assert_eq(message.payload, payload)
  }
  session.close()
}
