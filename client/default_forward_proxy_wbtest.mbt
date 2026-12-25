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
        "X-Report", "catalog",
      ),
    ] {
    let result = Ok(client.send(request)) catch { err => Err(err) }
    assert_true(
      result
      is Err(
        Io(
          "HTTP proxy buffered POST requires one Content-Type and 1–32768 body bytes",
        ),
      ) ||
      result
      is Err(
        Io("configured HTTP proxy GET/HEAD accepts only one bounded Accept"),
      ),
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
  let mixed_host = client.send(
    Request::new(
      verb="GET",
      url="http://catalog.test:" + origin_port + "/capitalized",
    ),
  )
  assert_eq(mixed_host.status, 200)
  assert_eq(mixed_host.url, "http://CATALOG.test:" + origin_port + "/edition")
  assert_eq(mixed_host.body, b"books")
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

///|
test "configured forward buffered POST admits one bounded Content-Type and optional Accept" {
  let post = Request::new(verb="POST", url="http://catalog.test/drafts")
    .header("Content-Type", "application/json")
    .body(b"{}")
  let url = Url::parse(post.url)
  assert_eq(buffered_forward_post(post, url).length, 2L)
  assert_eq(buffered_forward_post(post, url).accept, None)
  assert_eq(
    buffered_forward_post(post.header("aCcEpT", "text/plain"), url).accept,
    Some("text/plain"),
  )
  assert_eq(
    buffered_forward_post(post.body(Bytes::make(32768, b'x')), url).length,
    32768L,
  )
  for
    rejected in [
      post.body(b""),
      post.body(Bytes::make(32769, b'x')),
      post.header("Accept", "text/plain").header("Accept", "application/json"),
      post.header("Content-Type", "text/plain"),
      post.header("Authorization", "Bearer fixture"),
      post.header("Cookie", "theme=light"),
    ] {
    assert_true(
      (Ok(buffered_forward_post(rejected, url)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}

///|
test "configured forward buffered POST cannot follow a body-preserving redirect" {
  check_forward_redirect(true, "POST", 303)
  check_forward_redirect(true, "POST", 301)
  check_forward_redirect(true, "POST", 302)
  check_forward_redirect(true, "GET", 307)
  check_forward_redirect(true, "HEAD", 308)
  for status in [307, 308] {
    let blocked = Ok(check_forward_redirect(true, "POST", status)) catch {
      err => Err(err)
    }
    assert_true(
      blocked
      is Err(
        BadRedirect(
          "configured HTTP forwarding does not replay buffered POST bodies",
        ),
      ),
    )
  }
}

///|
test "configured forward reads accept one bounded Accept but explicit reads stay headerless" {
  let accepted = [("aCcEpT", "text/plain")]
  assert_eq(forward_read_accept(accepted, true), Some("text/plain"))
  assert_eq(forward_read_accept([], false), None)
  assert_true(
    (Ok(forward_read_accept(accepted, false)) catch { _ => Err(()) }) is Err(_),
  )
  for
    rejected in [
      accepted + [("Accept", "application/json")],
      [("Accept", " ")],
      [("Accept", "x".repeat(257))],
      [("X-Report", "catalog")],
    ] {
    assert_true(
      (Ok(forward_read_accept(rejected, true)) catch { _ => Err(()) }) is Err(_),
    )
  }
}

///|
test "configured forward writer includes exactly one bounded Accept" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let buffer = @buffer.Buffer()
  ignore(
    proxy.write_head_with_auth(
      buffer,
      Get,
      "http://catalog.test/books",
      None,
      origin_accept="text/plain",
    ),
  )
  assert_eq(
    buffer.to_bytes(),
    b"GET http://catalog.test/books HTTP/1.1\r\nHost: catalog.test\r\nAccept: text/plain\r\n\r\n",
  )
}
