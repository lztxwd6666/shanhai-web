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

///|
async test "default preference cookie updates before following a pooled HTTP/2 303" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let initial = mux_get(client, origin + "/theme-preference")
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"preference saved")
  assert_true(initial.header("x-fixture-session") is Some(_))
  assert_eq(initial.header("x-fixture-stream"), Some("1"))
  let saved = client.send(
    Request::new(verb="POST", url=origin + "/theme-save-and-view")
    .header("Content-Type", "application/json")
    .body(b"{\"theme\":\"dark\"}"),
  )
  assert_eq(saved.status, 200)
  assert_eq(saved.url, origin + "/theme-catalog-after-save")
  assert_eq(saved.body, b"dark catalog after save")
  assert_eq(saved.header("x-save-stream"), Some("3"))
  assert_eq(saved.header("x-fixture-stream"), Some("5"))
  assert_eq(
    saved.header("x-fixture-session"),
    initial.header("x-fixture-session"),
  )
  let later = mux_get(client, origin + "/theme-catalog")
  assert_eq(later.status, 200)
  assert_eq(later.body, b"dark catalog")
  assert_eq(later.header("x-fixture-stream"), Some("7"))
  assert_eq(
    later.header("x-fixture-session"),
    initial.header("x-fixture-session"),
  )
  println(
    "verified updated preference on the first HTTP/2 redirect hop and later GET",
  )
}
