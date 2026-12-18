///|
async test "configured forward Client validates before I/O" {
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:1")
  let client = Client::new()
    .https_connect_proxy(proxy)
    .http_forward_proxy(proxy)
  assert_true(client.connect_proxy is None)
  defer client.close()
  for
    request in [
      Request::new(verb="POST", url="http://127.0.0.1:1/catalog"),
      Request::new(verb="GET", url="http://127.0.0.1:1/catalog").header(
        "Accept", "text/plain",
      ),
    ] {
    let result = Ok(client.send(request)) catch { err => Err(err) }
    assert_true(
      result is Err(Io("HTTP proxy requests require GET or HEAD")) ||
      result is Err(Io("HTTP proxy requests must be headerless and bodyless")),
    )
  }
  let result = Ok(
    client.send(Request::new(verb="GET", url="https://127.0.0.1:1/catalog")),
  ) catch {
    err => Err(err)
  }
  assert_true(result is Err(BadUrl(_)))
  assert_true(client.https_connect_proxy(proxy).forward_proxy is None)
}

///|
async test "configured forward Client independent HTTP proxy" {
  guard @env.get_env_var("SHANHAI_FORWARD_FIXTURE_PROXY") is Some(proxy_port) &&
    @env.get_env_var("SHANHAI_FORWARD_FIXTURE_ORIGIN") is Some(origin_port) else {
    return
  }
  let host = "127.0.0.1:" + origin_port
  let url = "http://" + host
  let client = Client::new()
    .http_forward_proxy(
      HttpForwardProxy::parse("http://127.0.0.1:" + proxy_port),
    )
    .timeout_ms(2000)
  defer client.close()
  client.store_cookie("127.0.0.1", "theme=dark")
  let response = client.send(
    Request::new(verb="GET", url=url + "/start?kind=a/b#fragment"),
  )
  assert_eq(response.status, 200)
  assert_eq(response.url, url + "/books//daily?kind=a/b")
  assert_eq(response.body, b"books")
  assert_eq(response.header("content-type"), Some("text/plain"))
  assert_eq(client.cookie_header("127.0.0.1", "http"), Some("theme=dark"))
  let head = client.send(
    Request::new(verb="HEAD", url=url + "/books//daily?kind=a/b"),
  )
  assert_eq(head.status, 200)
  assert_eq(head.body, b"")
  assert_eq(head.header("content-length"), Some("5"))
  let limited = Ok(
    client
    .max_body_bytes(4L)
    .send(Request::new(verb="GET", url=url + "/books//daily?kind=a/b")),
  ) catch {
    err => Err(err)
  }
  assert_true(limited is Err(BodyTooLarge(4)))
  let redirect = Ok(client.send(Request::new(verb="GET", url=url + "/cross"))) catch {
    err => Err(err)
  }
  assert_true(redirect is Err(BadRedirect(_)))
  let closed = Ok(client.send(Request::new(verb="GET", url=url + "/close"))) catch {
    err => Err(err)
  }
  assert_true(closed is Err(Io(_)))
  assert_eq(client.pool_size(), 0)
}
