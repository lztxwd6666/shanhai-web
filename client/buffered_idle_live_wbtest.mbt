///|
async fn verify_buffered_idle_catalog(
  origin : String,
  ca : String,
  retire : Bool,
) -> Unit {
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let base = origin +
    "/buffered-idle/" +
    (if retire { "retire" } else { "quiet" })
  let seed = client.send(Request::new(verb="GET", url=base + "/seed"))
  assert_eq(seed.status, 200)
  assert_eq(seed.body, b"catalog ready")
  let old_socket = seed.header("x-fixture-connection").unwrap()
  guard client.negotiated_idle.get((origin_of(Url::parse(origin)), ca))
    is Some([lease]) else {
    fail("expected warmed verified HTTP/1.1 lease")
  }
  assert_eq(lease.direct_h1_socket_state(), 1)
  if retire {
    let control = Client::new().tls_root(ca).timeout_ms(5000)
    defer control.close()
    let closed = control.send(Request::new(verb="GET", url=base + "/close"))
    assert_eq(closed.status, 200)
    assert_eq(closed.body, b"idle catalog connection closed")
    // Observe the already queued close without consuming peer bytes.
    @async.with_timeout(
      2000,
      () => {
        while lease.direct_h1_socket_state() == 1 {
          @async.sleep(1)
        }
      },
      error=ClientError::Timeout,
    )
    assert_eq(lease.direct_h1_socket_state(), 0)
  }
  let saved = client.send(
    Request::new(verb="POST", url=base + "/save")
    .header("Content-Type", "text/plain")
    .body(b"title=Oak"),
  )
  assert_eq(saved.status, 201)
  assert_eq(saved.body, b"catalog saved")
  let new_socket = saved.header("x-fixture-connection").unwrap()
  if retire {
    assert_true(old_socket != new_socket)
  } else {
    assert_eq(old_socket, new_socket)
  }
  let receipt = client.send(Request::new(verb="GET", url=base + "/readback"))
  assert_eq(receipt.status, 200)
  assert_eq(receipt.body, b"title=Oak")
  assert_eq(receipt.header("x-fixture-connection"), Some(new_socket))
}

///|
async test "default buffered idle HTTPS HTTP1 retires observed closed socket before POST" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_buffered_idle_catalog(origin, ca, true)
}

///|
async test "default buffered idle HTTPS HTTP1 keeps quiet socket for POST" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_buffered_idle_catalog(origin, ca, false)
}
