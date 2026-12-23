///|
async test "Client send_upload streams two chunks before a normal TLS receipt" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer control.close()
  for mode in ["fixed", "chunked", "empty", "eof", "h2"] {
    let origin = if mode == "h2" { h2_origin } else { origin }
    let client = Client::new()
      .tls_root(ca)
      .timeout_ms(5000)
      .max_body_bytes(1024L)
    defer client.close()
    let jar = origin + "/pump-jar?mode=" + mode
    let initial = client.send(Request::new(verb="GET", url=jar))
    assert_eq(initial.status, 200)
    assert_eq(initial.body, b"light preference saved")
    let mut pulls = 0
    let response = client.send_upload(
      Request::new(verb="POST", url=origin + "/pump-receipt?mode=" + mode).header(
        "Accept", "text/plain",
      ),
      content_type="application/octet-stream",
      content_length=12L,
      next_chunk=() => {
        pulls += 1
        if pulls == 1 {
          Some(b"first ")
        } else {
          assert_eq(pulls, 2)
          let ready = control.send(
            Request::new(
              verb="GET",
              url=origin + "/pump-first-chunk?mode=" + mode,
            ),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first chunk received")
          Some(b"second")
        }
      },
    )
    assert_eq(pulls, 2)
    let readback = client.send(Request::new(verb="GET", url=jar))
    assert_eq(readback.status, 200)
    assert_eq(readback.body, b"dark preference retained")
    if mode == "empty" {
      assert_eq(response.status, 204)
      assert_eq(response.body, b"")
    } else {
      assert_eq(response.status, 201)
      assert_eq(response.body, b"verified streaming receipt")
    }
    if mode == "chunked" {
      assert_eq(response.header("transfer-encoding"), Some("chunked"))
      assert_eq(response.header("x-receipt"), None)
    }
    if mode == "eof" {
      assert_eq(response.header("content-length"), None)
      assert_eq(response.header("transfer-encoding"), None)
    }
    if mode == "h2" {
      assert_eq(response.header("x-fixture-protocol"), Some("h2"))
    }
  }
}

///|
async test "Client send_upload retains the strict HTTP2 upload EOF contract" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let mut pulls = 0
  let response = client.send_h2_upload(
    Request::new(verb="POST", url=origin + "/echo-size"),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => Some(b"second")
        _ => None
      }
    },
  )
  assert_eq(response.status, 200)
  assert_eq(response.body, b"12|102|100")
  assert_eq(pulls, 3)
  assert_eq(client.pool_size(), 1)
}
