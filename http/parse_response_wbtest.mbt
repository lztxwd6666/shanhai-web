///|
test "response head at its configured limit ignores following body bytes" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
  let expected = wire.length() - 5
  let limits = { head: expected, fields: 1, line: 64, }
  match parse_response_head(wire, limits~) {
    Complete(head, consumed) => {
      assert_eq(head.status, 200)
      assert_eq(consumed, expected)
      assert_eq(wire[consumed:], b"hello")
    }
    Incomplete => fail("expected a complete response at the head limit")
  }
}

///|
test "response head respects configured byte, field-count and field-line budgets" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 0\r\n\r\n"
  for
    limits in [
      { head: wire.length() - 1, fields: 2, line: 64, },
      { head: wire.length(), fields: 1, line: 64, },
      { head: wire.length(), fields: 2, line: 12, },
    ] {
    let rejected = try {
      ignore(parse_response_head(wire, limits~))
      false
    } catch {
      ParseError::TooLarge(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}
