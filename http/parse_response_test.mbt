///|
test "response head consumes the exact GET prefix and leaves the content unread" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
  let expected = wire.length() - 5
  match parse_response_head(wire) {
    Complete(head, consumed) => {
      assert_eq(head.version, Http11)
      assert_eq(head.status, 200)
      assert_eq(head.headers.get("content-type"), Some("text/plain"))
      assert_eq(head.headers.get("content-length"), Some("5"))
      assert_eq(consumed, expected)
      assert_eq(wire[consumed:], b"hello")
    }
    Incomplete => fail("expected a complete GET response head")
  }
}

///|
test "HEAD metadata survives without requiring a response body" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 31\r\nETag: \"report-v1\"\r\n\r\n"
  match parse_response_head(wire) {
    Complete(head, consumed) => {
      assert_eq(consumed, wire.length())
      assert_eq(head.headers.get("Content-Length"), Some("31"))
      assert_eq(head.headers.get("ETag"), Some("\"report-v1\""))
    }
    Incomplete => fail("expected a complete HEAD response head")
  }
}

///|
test "ordinary response prefixes wait for the closing empty line" {
  let wire = b"HTTP/1.1 304 Not Modified\r\nETag: \"report-v1\"\r\n\r\n"
  for size in 0..<wire.length() {
    assert_true(parse_response_head(wire[:size]) is Incomplete)
  }
  match parse_response_head(wire) {
    Complete(head, consumed) => {
      assert_eq(head.status, 304)
      assert_eq(consumed, wire.length())
    }
    Incomplete => fail("expected a complete conditional GET response")
  }
}

///|
test "HTTP/1.0 response retains repeated fields in arrival order" {
  let wire = b"HTTP/1.0 200\r\nSet-Cookie: locale=en\r\nSet-Cookie: view=compact\r\n\r\n"
  match parse_response_head(wire) {
    Complete(head, consumed) => {
      assert_eq(head.version, Http10)
      assert_eq(head.status, 200)
      assert_eq(head.headers.get_all("set-cookie"), [
        "locale=en", "view=compact",
      ])
      assert_eq(consumed, wire.length())
    }
    Incomplete => fail("expected a complete HTTP/1.0 response")
  }
}
