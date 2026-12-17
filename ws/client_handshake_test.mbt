///|
test "WebSocket client validates the RFC upgrade and the offered subprotocol" {
  let input = b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: WebSocket\r\nConnection: keep-alive, Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Protocol: chat\r\n\r\n"
  guard @http.parse_response_head(input[:]) is Complete(head, consumed) else {
    fail("expected complete response")
  }
  assert_eq(consumed, input.length())
  assert_eq(
    validate_client_handshake(head, "dGhlIHNhbXBsZSBub25jZQ==", offered_protocols=[
      "chat", "reader",
    ]),
    Some("chat"),
  )
}

///|
test "WebSocket client reports an ordinary HTTP response without upgrading" {
  let input = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n"
  guard @http.parse_response_head(input[:]) is Complete(head, _) else {
    fail("expected complete response")
  }
  let refused = try {
    ignore(validate_client_handshake(head, "dGhlIHNhbXBsZSBub25jZQ=="))
    false
  } catch {
    ClientHandshakeError::HttpStatus(200) => true
    _ => false
  }
  assert_true(refused)
}
