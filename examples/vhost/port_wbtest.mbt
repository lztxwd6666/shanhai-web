///|
test "the vhost port defaults only when unset" {
  assert_eq(parse_port(None), 8443)
  assert_eq(parse_port(Some("9443")), 9443)
  assert_eq(parse_port(Some("0")), 0)
}

///|
test "a malformed VHOST_PORT reports the typo instead of taking the default" {
  let message = try {
    let port = parse_port(Some("84x3"))
    fail("the malformed port was not rejected: \{port}")
  } catch {
    Failure(message) => message
  }
  assert_eq(message, "VHOST_PORT is not a number: 84x3")
}
