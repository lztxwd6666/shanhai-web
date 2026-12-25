///|
async fn verify_configured_proxy_dns(
  proxy_url : String,
  preferred : String,
) -> HttpForwardProxy {
  let url = Url::parse(proxy_url)
  assert_eq(url.host, "localhost")
  let first = @socket.Addr::resolve(url.host, port=url.port.to_uint16())
  assert_eq(
    match first.ip {
      @socket.IpAddr::Ipv4(_) => "ipv4"
      @socket.IpAddr::Ipv6(_, ..) => "ipv6"
    },
    preferred,
  )
  HttpForwardProxy::parse(proxy_url)
}

///|
async test "configured proxy DNS alternate carries ordinary forward requests" {
  guard @env.get_env_var("SHANHAI_PROXY_DNS_URL") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_DNS_FIRST") is Some(first) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) else {
    return
  }
  let proxy = verify_configured_proxy_dns(proxy_url, first)
  let client = Client::new()
    .http_forward_proxy(proxy)
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let response = client.send(Request::new(verb="GET", url=origin + "/books"))
  assert_eq(response.status, 200)
  assert_eq(response.body, b"forward-ok|seen=no")
  let authority = Url::parse(origin).authority
  assert_eq(response.header("x-fixture-origin-host"), Some(authority))
  assert_eq(response.header("x-proxy-auth-seen"), Some("yes"))
  let body = @buffer.Buffer()
  let head = client.receive_stream(
    Request::new(verb="GET", url=origin + "/books?stream=1"),
    on_chunk=chunk => body.write_bytesview(chunk),
  )
  assert_eq(head.status, 200)
  assert_true(head.headers.contains(("x-fixture-origin-host", authority)))
  assert_true(head.headers.contains(("x-proxy-auth-seen", "yes")))
  assert_eq(body.to_bytes(), response.body)
  assert_eq(client.pool_size(), 0)
}

///|
async test "configured proxy DNS alternate carries verified CONNECT requests" {
  guard @env.get_env_var("SHANHAI_PROXY_DNS_URL") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_DNS_FIRST") is Some(first) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let proxy = verify_configured_proxy_dns(proxy_url, first)
  for
    (origin, expected) in [
      (h1_origin, b"secure-ok|seen=no"),
      (h2_origin, b"h2 secure"),
    ] {
    let client = Client::new()
      .tls_root(ca)
      .https_connect_proxy(proxy)
      .proxy_auth("ada", "s3:cret")
      .timeout_ms(5000)
    defer client.close()
    let authority = Url::parse(origin).authority
    let response = client.send(Request::new(verb="GET", url=origin + "/secure"))
    assert_eq(response.status, 200)
    assert_eq(response.body, expected)
    assert_eq(response.header("x-fixture-origin-host"), Some(authority))
    assert_eq(response.header("x-fixture-origin-sni"), Some("localhost"))
    assert_eq(response.header("x-fixture-tunnel"), Some("yes"))
    let body = @buffer.Buffer()
    let head = client.receive_stream(
      Request::new(verb="GET", url=origin + "/secure?stream=1"),
      on_chunk=chunk => body.write_bytesview(chunk),
    )
    assert_eq(head.status, 200)
    assert_true(head.headers.contains(("x-fixture-origin-host", authority)))
    assert_true(head.headers.contains(("x-fixture-origin-sni", "localhost")))
    assert_true(head.headers.contains(("x-fixture-tunnel", "yes")))
    assert_eq(body.to_bytes(), expected)
    assert_eq(client.pool_size(), 0)
  }
}
