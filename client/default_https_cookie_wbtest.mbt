///|
async fn read_theme_catalog(
  client : Client,
  origin : String,
) -> Array[Response] {
  let first = mux_get(client, origin + "/theme-preference")
  assert_eq(first.status, 200)
  assert_eq(first.body, b"preference saved")
  let next = mux_get(client, origin + "/theme-catalog")
  assert_eq(next.status, 200)
  assert_eq(next.body, b"light catalog")
  let changed = client.send(
    Request::new(verb="POST", url=origin + "/theme-preference")
    .header("Content-Type", "application/json")
    .body(b"{\"theme\":\"dark\"}"),
  )
  assert_eq(changed.status, 200)
  assert_eq(changed.body, b"preference saved")
  let last = mux_get(client, origin + "/theme-catalog")
  assert_eq(last.status, 200)
  assert_eq(last.body, b"dark catalog")
  [first, next, changed, last]
}

///|
async test "default preference cookie on pooled and sequential HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let responses = read_theme_catalog(client, origin)
    for i, response in responses {
      assert_true(response.header("x-fixture-session") is Some(_))
      if idle > 0 {
        assert_eq(
          response.header("x-fixture-session"),
          responses[0].header("x-fixture-session"),
        )
        assert_eq(
          response.header("x-fixture-stream"),
          Some((1 + i * 2).to_string()),
        )
      } else {
        if i > 0 {
          assert_true(
            response.header("x-fixture-session") !=
            responses[i - 1].header("x-fixture-session"),
          )
        }
        assert_eq(response.header("x-fixture-stream"), Some("1"))
      }
    }
  }
}

///|
async test "default preference cookie on negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = read_theme_catalog(client, origin)
  assert_true(responses[0].header("x-loopback-connection") is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(
      response.header("x-loopback-connection"),
      responses[0].header("x-loopback-connection"),
    )
  }
}
