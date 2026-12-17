///|
test "numeric TCP peers preserve explicit ports or use only the supplied default" {
  let v4 = parse_numeric_tcp_peer("127.0.0.1:3128", default_port=80)
  assert_eq(v4.to_string(), "127.0.0.1:3128")
  let v6 = parse_numeric_tcp_peer("[::1]", default_port=80)
  assert_eq(v6.to_string(), "[::1]:80")
  let plain = parse_numeric_tcp_peer("127.0.0.1", default_port=80)
  assert_eq(plain.to_string(), "127.0.0.1:80")
}

///|
test "numeric TCP peers reject hostnames, wildcard addresses and absent ports" {
  for
    authority in [
      "relay.test:3128", "0.0.0.0:3128", "[::]:3128", "127.0.0.1", "127.0.0.1:0",
    ] {
    let rejected = try {
      ignore(parse_numeric_tcp_peer(authority, default_port=0))
      false
    } catch {
      TcpConnectError::BadEndpoint => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "explicit TCP connect rejects a nonpositive deadline before opening" {
  let rejected = try {
    ignore(TcpTransport::connect_numeric("127.0.0.1:1", timeout_ms=0))
    false
  } catch {
    TcpConnectError::InvalidTimeout(0) => true
    _ => false
  }
  assert_true(rejected)
}
