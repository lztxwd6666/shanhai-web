///|
test "buffered forward HEAD preserves length metadata and the unread suffix" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 42\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n"
  guard decode_http_forward_response_prefix(Head, wire, max_body_bytes=0)
    is Complete(head, body, consumed) else {
    fail("expected a complete buffered HEAD")
  }
  assert_eq(head.headers.get("Content-Length"), Some("42"))
  assert_eq(body, b"")
  assert_eq(wire[consumed:], b"HTTP/1.1 204 No Content\r\n\r\n")
}

///|
test "buffered forward delivery checks the body budget before waiting" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n"
  let rejected = try {
    ignore(decode_http_forward_response_prefix(Get, wire, max_body_bytes=4))
    false
  } catch {
    HttpForwardResponseDecodeError::Delivery(
      BodyLimitExceeded(limit~, declared~),
    ) => limit == 4L && declared == 5L
    _ => false
  }
  assert_true(rejected)
}

///|
test "buffered forward delivery enforces an informational response budget" {
  let wire = b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
  let rejected = try {
    ignore(
      decode_http_forward_response_prefix(
        Get,
        wire,
        max_body_bytes=0,
        max_informational_heads=0,
      ),
    )
    false
  } catch {
    HttpForwardResponseDecodeError::InformationalLimit(0) => true
    _ => false
  }
  assert_true(rejected)
  guard decode_http_forward_response_prefix(
      Get,
      wire,
      max_body_bytes=0,
      max_informational_heads=1,
    )
    is Complete(head, body, consumed) else {
    fail("expected empty GET")
  }
  assert_eq(head.status, 200)
  assert_eq(body, b"")
  assert_eq(consumed, wire.length())
}
