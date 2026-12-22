///|
async test "proxy authentication sends credentials only to the proxy and reports 407" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(http_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(https_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let proxy = HttpForwardProxy::parse(proxy_url) catch {
    _ => fail("proxy parse")
  }
  let unauthenticated = Client::new().http_forward_proxy(proxy).timeout_ms(2000)
  defer unauthenticated.close()
  let refused = try {
    ignore(
      unauthenticated.send(Request::new(verb="GET", url=http_origin + "/books")),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(refused)
  let wrong = Client::new()
    .http_forward_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "wrong") catch {
      _ => fail("wrong proxy auth builder")
    }
  defer wrong.close()
  let wrong_refused = try {
    ignore(wrong.send(Request::new(verb="GET", url=http_origin + "/books")))
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(wrong_refused)
  let good = Client::new()
    .http_forward_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "s3:cret") catch {
      _ => fail("proxy auth builder")
    }
  defer good.close()
  let forwarded = good.send(
    Request::new(verb="GET", url=http_origin + "/books"),
  ) catch {
    _ => fail("forwarded request")
  }
  assert_eq(forwarded.status, 200)
  assert_eq(forwarded.body, b"forward-ok|seen=no")
  assert_eq(forwarded.header("x-proxy-auth-seen"), Some("yes"))
  // CONNECT: 407 without or with wrong credentials; correct credentials
  // tunnel TLS and never leak the proxy header into the origin request.
  let connect_no_auth = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
  defer connect_no_auth.close()
  let connect_refused = try {
    ignore(
      connect_no_auth.send(
        Request::new(verb="GET", url=https_origin + "/secure"),
      ),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(connect_refused)
  let connect_wrong = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "wrong") catch {
      _ => fail("CONNECT wrong auth builder")
    }
  defer connect_wrong.close()
  let connect_wrong_refused = try {
    ignore(
      connect_wrong.send(Request::new(verb="GET", url=https_origin + "/secure")),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(connect_wrong_refused)
  let secure = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "s3:cret") catch {
      _ => fail("CONNECT auth builder")
    }
  defer secure.close()
  let secure_response = secure.send(
    Request::new(verb="GET", url=https_origin + "/secure"),
  ) catch {
    _ => fail("secure request")
  }
  assert_eq(secure_response.status, 200)
  assert_eq(secure_response.body, b"secure-ok|seen=no")
}

///|
async test "authenticated CONNECT carries default conditional GET over verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let url = origin + "/books"
  let ordinary = client.send(Request::new(verb="GET", url~))
  assert_eq(ordinary.status, 200)
  assert_eq(ordinary.body, b"h2 secure")
  guard ordinary.header("etag") is Some(tag) else { fail("missing entity tag") }
  let revalidated = client.send(
    Request::new(verb="GET", url~).header("If-None-Match", tag),
  )
  assert_eq(revalidated.status, 304)
  assert_eq(revalidated.header("content-length"), Some("9"))
  assert_eq(revalidated.body, b"")
  for response in [ordinary, revalidated] {
    assert_eq(response.header("x-origin-alpn"), Some("h2"))
    assert_eq(response.header("x-origin-proxy-auth"), Some("absent"))
    assert_eq(response.header("x-fixture-tunnel"), Some("yes"))
  }
}

///|
async test "authenticated CONNECT follows a same-origin HTTP/2 redirect on a fresh tunnel" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let result = client.send(
    Request::new(verb="GET", url=origin + "/redirect-start"),
  )
  assert_eq(result.status, 200)
  assert_eq(result.url, origin + "/redirect-receipt")
  assert_eq(result.body, b"receipt on fresh tunnel")
  assert_eq(result.header("x-origin-alpn"), Some("h2"))
  assert_eq(result.header("x-origin-proxy-auth"), Some("absent"))
  assert_eq(result.header("x-fixture-connects"), Some("2"))
}

///|
async test "authenticated CONNECT buffered POST follows 303 as a fresh receipt GET" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let receipt = client.send(
    Request::new(verb="POST", url=origin + "/tunnel-save")
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{\"title\":\"Oak\"}"),
  )
  assert_eq(receipt.status, 200)
  assert_eq(receipt.url, origin + "/tunnel-saved")
  assert_eq(receipt.body, b"receipt: one POST, one GET, two tunnels")
  assert_eq(receipt.header("x-origin-alpn"), Some("h2"))
  assert_eq(receipt.header("x-fixture-connects"), Some("2"))
  println(
    "verified buffered POST and 303 receipt GET over two authenticated HTTP/2 tunnels",
  )
}
