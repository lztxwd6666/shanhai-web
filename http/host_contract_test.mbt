///|
/// Validate the received Host before absolute-form replaces it (RFC 9112
/// §§3.2, 3.2.2). HTTP/1.0 still permits an omitted Host.
test "wire Host is required once even on absolute-form HTTP/1.1 requests" {
  let line = b"GET http://example.org/page HTTP/1.1\r\n"
  for
    fields in [
      b"", b"Host: example.org\r\nhost: example.org\r\n", b"Host: example.org:port\r\n",
    ] {
    let invalid = try {
      ignore(parse_head(line + fields + b"\r\n", limits=default_limits))
      false
    } catch {
      ParseError::Malformed(_) => true
      _ => fail("expected a malformed head")
    }
    assert_true(invalid)
  }
  let raw = line + b"Host: example.org\r\n\r\n"
  guard parse_head(raw, limits=default_limits) is Complete(req, used) else {
    fail("incomplete request")
  }
  assert_eq(used, raw.length())
  assert_eq(req.host(), Some("example.org"))
  assert_eq(req.path(), "/page")
  let old = b"GET http://example.org/page HTTP/1.0\r\n\r\n"
  guard parse_head(old, limits=default_limits) is Complete(req, _) else {
    fail("incomplete request")
  }
  assert_eq(req.host(), Some("example.org"))
}

///|
test "wire Host accepts RFC 3986 IP literals including an IPv4 tail" {
  for
    (wire, expected) in [
      ("[::]", "[::]"),
      ("[2001:DB8:1:2:3:4:5:6]", "[2001:db8:1:2:3:4:5:6]"),
      ("[::FFFF:192.0.2.1]:8443", "[::ffff:192.0.2.1]"),
      ("[2001:db8:0:1:2:3:192.0.2.1]", "[2001:db8:0:1:2:3:192.0.2.1]"),
      ("[v1.a:b]", "[v1.a:b]"),
    ] {
    let raw = @utf8.encode("GET / HTTP/1.1\r\nHost: \{wire}\r\n\r\n")
    guard parse_head(raw, limits=default_limits) is Complete(req, _) else {
      fail("incomplete request")
    }
    assert_eq(req.host(), Some(expected))
  }
}

///|
test "normalized host names and IP literals follow their own grammar" {
  assert_eq(normalize_host("caf%C3%A9.example"), Some("caf%c3%a9.example"))
  assert_eq(normalize_host("ex%ample.org"), None)
  assert_eq(normalize_host("[2001:db8:1]"), None)
  assert_eq(normalize_host("[2001::db8::1]"), None)
  assert_eq(normalize_host("[::ffff:192.0.2.256]"), None)
  assert_eq(normalize_host("[::ffff:192.0.02.1]"), None)
  assert_eq(normalize_host("[v1.]"), None)
}
