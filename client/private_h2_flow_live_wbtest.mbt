///|
async test "default unpooled HTTP2 buffered write uses peer flow credit" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let url = origin + "/private-flow-report"
  let parsed = Url::parse(url)
  client.store_cookie(parsed.host, "theme=light")
  let body = @utf8.encode("{\"report\":\"" + "r".repeat(8179) + "\"}")
  assert_eq(body.length(), 8192)
  let result = client.send(
    Request::new(verb="POST", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(body),
  )
  assert_eq(result.status, 201)
  assert_eq(result.body, b"accepted exact 8192-byte report")
  assert_eq(result.header("x-fixture-report-count"), Some("1"))
  assert_eq(client.request_cookie_header(parsed), Some("theme=dark"))
  assert_eq(client.pool_size(), 0)
  println(
    "direct verified HTTP/2: exact 8192-byte POST via 4096-byte peer credit, pool empty",
  )
}

///|
async test "default CONNECT HTTP2 buffered write uses origin flow credit" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let url = origin + "/tunnel-flow-report"
  let body = @utf8.encode("{\"report\":\"" + "r".repeat(8179) + "\"}")
  assert_eq(body.length(), 8192)
  let result = client.send(
    Request::new(verb="POST", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(body),
  )
  assert_eq(result.status, 201)
  assert_eq(result.body, b"accepted exact CONNECT 8192-byte report")
  assert_eq(result.header("x-fixture-report-count"), Some("1"))
  assert_eq(result.header("x-fixture-initial-window"), Some("4096"))
  guard result.header("x-fixture-tunnel") is Some(tunnel) &&
    result.header("x-fixture-accepted-tunnels") is Some(accepted) else {
    fail("missing authenticated CONNECT fixture observation")
  }
  assert_eq(client.pool_size(), 0)
  println(
    "CONNECT verified HTTP/2: exact 8192-byte POST via 4096-byte origin credit, pool empty; tunnel " +
    tunnel +
    ", total accepted " +
    accepted,
  )
}
