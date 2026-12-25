///|
async test "default configured forward Accept reaches POST then 303 receipt and HEAD" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let client = Client::new()
    .http_forward_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let receipt_url = origin + "/accept-forward/receipt"
  let received = client.send(
    Request::new(
      verb="POST",
      url=origin + "/accept-forward/drafts?mode=receipt",
    )
    .header("aCcEpT", "text/plain")
    .header("Content-Type", "application/json")
    .body(b"{\"title\":\"Oak\"}"),
  )
  assert_eq(received.status, 200)
  assert_eq(received.url, receipt_url)
  assert_eq(received.body, b"negotiated receipt: one POST, one GET")
  assert_eq(received.header("content-type"), Some("text/plain"))
  assert_eq(received.header("x-fixture-accept"), Some("text/plain"))
  assert_eq(received.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(received.header("x-fixture-proxy-receipt"), Some("fresh"))
  let head = client
    .max_body_bytes(0L)
    .send(
      Request::new(verb="HEAD", url=receipt_url).header("Accept", "text/plain"),
    )
  assert_eq(head.status, 200)
  assert_eq(head.body, b"")
  assert_eq(head.header("content-type"), Some("text/plain"))
  assert_eq(
    head.header("content-length"),
    Some(received.body.length().to_string()),
  )
  assert_eq(head.header("x-fixture-accept"), Some("text/plain"))
  assert_eq(head.header("x-fixture-proxy-receipt"), Some("fresh"))
  assert_eq(head.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(client.pool_size(), 0)
}
