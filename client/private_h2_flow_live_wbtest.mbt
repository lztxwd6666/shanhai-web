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
