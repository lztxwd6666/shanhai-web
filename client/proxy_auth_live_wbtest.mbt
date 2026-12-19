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
