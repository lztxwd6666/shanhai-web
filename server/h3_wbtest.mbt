///|
/// The HTTP/3 mapping is package-private and needs no libquiche, so it is
/// pinned here rather than in an end-to-end test.

///|
test "HTTP/3 :authority wins over a conflicting Host" {
  let request = match
    to_web_request(
      [
        (":method", "GET"),
        (":scheme", "http"),
        (":path", "/"),
        (":authority", "victim.example"),
        ("host", "attacker.example"),
      ],
      b"",
    ) {
    Some(r) => r
    None => fail("no request")
  }
  assert_eq(request.header("host"), Some("victim.example"))
}

///|
test "HTTP/3 without an authority keeps the Host field" {
  let request = match
    to_web_request(
      [
        (":method", "GET"),
        (":scheme", "http"),
        (":path", "/"),
        ("host", "attacker.example"),
      ],
      b"",
    ) {
    Some(r) => r
    None => fail("no request")
  }
  assert_eq(request.header("host"), Some("attacker.example"))
}
