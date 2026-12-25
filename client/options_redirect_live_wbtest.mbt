///|
async fn verify_options_alias(
  client : Client,
  origin : String,
) -> (Response, Response) {
  let warm = discover_catalog(client, origin)
  let result = client
    .max_body_bytes(0L)
    .send(Request::new(verb="OPTIONS", url=origin + "/capabilities-old"))
  assert_eq(result.status, 204)
  assert_eq(result.body, b"")
  assert_eq(result.url, origin + "/capabilities")
  assert_eq(result.header("allow"), Some("GET, HEAD, OPTIONS"))
  assert_eq(result.header("x-capability-alias-count"), Some("2"))
  (warm, result)
}

///|
async test "default OPTIONS redirect follows both aliases on verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (warm, result) = verify_options_alias(client, origin)
  let session = warm.header("x-fixture-session")
  assert_true(session is Some(_))
  assert_eq(result.header("x-fixture-session"), session)
  assert_eq(warm.header("x-fixture-stream"), Some("1"))
  assert_eq(result.header("x-fixture-stream"), Some("7"))
}

///|
async test "default OPTIONS redirect follows both aliases on negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (warm, result) = verify_options_alias(client, origin)
  let connection = warm.header("x-loopback-connection")
  assert_true(connection is Some(_))
  assert_eq(result.header("x-loopback-connection"), connection)
  assert_eq(result.header("x-loopback-alpn"), Some("http/1.1"))
}
