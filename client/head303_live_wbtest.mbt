///|
async fn verify_head303(client : Client, origin : String) -> Response {
  let reply = client
    .max_body_bytes(0L)
    .send(Request::new(verb="HEAD", url=origin + "/metadata-alias"))
  assert_eq(reply.status, 200)
  assert_eq(reply.body, b"")
  assert_eq(reply.url, origin + "/metadata-book")
  assert_eq(reply.header("content-length"), Some("5"))
  assert_eq(reply.header("x-fixture-method"), Some("HEAD"))
  reply
}

///|
async test "default HEAD 303 retains metadata-only lookup over HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let reply = verify_head303(client, origin)
  assert_eq(reply.header("x-fixture-stream"), Some("3"))
  let next = client.send(
    Request::new(verb="GET", url=origin + "/metadata-book"),
  )
  assert_eq(next.body, b"books")
  assert_eq(next.header("x-fixture-stream"), Some("5"))
  assert_eq(next.header("x-fixture-session"), reply.header("x-fixture-session"))
}

///|
async test "default HEAD 303 retains metadata-only lookup over negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let reply = verify_head303(client, origin)
  let next = client.send(
    Request::new(verb="GET", url=origin + "/metadata-book"),
  )
  assert_eq(next.body, b"books")
  assert_true(reply.header("x-fixture-session") is Some(_))
  assert_eq(next.header("x-fixture-session"), reply.header("x-fixture-session"))
  assert_eq(reply.header("x-fixture-alpn"), Some("http/1.1"))
  assert_eq(reply.header("x-metadata-alias-same-socket"), Some("yes"))
}

///|
async test "default HEAD 303 retains metadata-only lookup through HTTP proxy" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let client = Client::new()
    .http_forward_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let reply = verify_head303(client, origin)
  assert_eq(reply.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(reply.header("x-origin-proxy-auth"), Some("absent"))
  assert_eq(client.pool_size(), 0)
}
