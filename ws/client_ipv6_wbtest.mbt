///|
async test "owned plain WS rejects ambiguous host and authority forms before dialing" {
  for
    host in [
      "::1", "[::1]:80", "[::1", "[127.0.0.1]", "[v1.a:b]", "[fe80::1%25eth0]", "[2001:db8:::1]",
    ] {
    let refused = try {
      let session = ClientSession::connect(host, port=1, timeout_ms=100)
      session.abort()
      false
    } catch {
      ClientSessionError::InvalidEndpoint => true
      err => raise err
    }
    assert_true(refused, msg=host)
  }
}

///|
async test "verified TLS and plaintext bearer policy do not widen to bracketed IPv6" {
  let tls_refused = try {
    let session = ClientSession::connect_tls("[::1]", port=1, timeout_ms=100)
    session.abort()
    false
  } catch {
    ClientSessionError::InvalidEndpoint => true
    err => raise err
  }
  assert_true(tls_refused)
  let protocol_tls_refused = try {
    let session = ClientSession::connect_protocol(
      "[::1]",
      port=1,
      timeout_ms=100,
      protocol="catalog.v2",
      secure=true,
    )
    session.abort()
    false
  } catch {
    ClientSessionError::InvalidEndpoint => true
    err => raise err
  }
  assert_true(protocol_tls_refused)
  let deflate_tls_refused = try {
    let session = ClientSession::connect_deflate(
      "[::1]",
      port=1,
      timeout_ms=100,
      secure=true,
    )
    session.abort()
    false
  } catch {
    ClientSessionError::InvalidEndpoint => true
    ClientSessionError::CompressionUnavailable => !@deflate.available()
    err => raise err
  }
  assert_true(deflate_tls_refused)
  let multi_tls_refused = try {
    let (session, _) = ClientSession::connect_tls_protocols(
      "[::1]",
      port=1,
      timeout_ms=100,
      protocols=["catalog.v2"],
    )
    session.abort()
    false
  } catch {
    ClientSessionError::InvalidEndpoint => true
    err => raise err
  }
  assert_true(multi_tls_refused)
  let bearer_refused = try {
    let session = ClientSession::connect_protocol(
      "[::1]",
      port=1,
      timeout_ms=100,
      protocol="catalog.v2",
      secure=false,
      bearer_token="fixture",
    )
    session.abort()
    false
  } catch {
    ClientSessionError::InvalidEndpoint => true
    err => raise err
  }
  assert_true(bearer_refused)
}

///|
test "plaintext owned session authority keeps bracketed IPv6 and separate port" {
  assert_eq(client_session_authority("[::1]", 80, true), "[::1]:80")
  assert_eq(
    client_session_authority("[2001:DB8::1]", 8443, true),
    "[2001:DB8::1]:8443",
  )
  assert_eq(
    client_session_authority("Catalog.test", 80, false),
    "Catalog.test:80",
  )
}

///|
async test "unspecified numeric IPv6 peers are refused without connecting" {
  for host in ["[::]", "[0:0:0:0:0:0:0:0]"] {
    let refused = try {
      let session = ClientSession::connect(host, port=1, timeout_ms=100)
      session.abort()
      false
    } catch {
      ClientSessionError::Connect(@server.TcpConnectError::BadEndpoint) => true
      err => raise err
    }
    assert_true(refused, msg=host)
  }
}
