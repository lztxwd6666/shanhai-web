///|
async test "default verified HTTPS response stream delivers a report before peer completion" {
  verify_streamed_report(protected_report=false)
}

///|
async test "default verified HTTPS response stream delivers a protected bearer report" {
  verify_streamed_report(protected_report=true)
}

///|
async fn verify_streamed_report(protected_report~ : Bool) -> Unit {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(tunneled_h1) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(tunneled_h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for
    (origin, protocol, mode, tunneled) in [
      (h1_origin, "http/1.1", "fixed", false),
      (h1_origin, "http/1.1", "chunked", false),
      (h1_origin, "http/1.1", "tls-close", false),
      (h2_origin, "h2", "h2", false),
      (tunneled_h1, "http/1.1", "chunked", true),
      (tunneled_h2, "h2", "h2", true),
    ] {
    let base = Client::new()
      .tls_root(ca)
      .timeout_ms(5000)
      .max_body_bytes(20480L)
    let control_base = Client::new().tls_root(ca).timeout_ms(5000)
    let (client, control) = if tunneled {
      let proxy = HttpForwardProxy::parse(proxy_url)
      (
        base.https_connect_proxy(proxy).proxy_auth("ada", "s3:cret"),
        control_base.https_connect_proxy(proxy).proxy_auth("ada", "s3:cret"),
      )
    } else {
      (base, control_base)
    }
    defer client.close()
    defer control.close()
    let suffix = if protected_report { "&protected=1" } else { "" }
    let url = origin + "/client-report/download?mode=" + mode + suffix
    let get = Request::new(verb="GET", url~).header("Accept", "text/csv")
    let request = if protected_report {
      get.header("aUtHoRiZaTiOn", "Bearer fixture.report_42~=")
    } else {
      get
    }
    let body = @buffer.Buffer()
    let mut heads = 0
    let mut released = false
    let received = client.receive_stream(
      request,
      on_head=head => {
        heads += 1
        assert_eq(head.status, 200)
        assert_eq(head.url, url)
        assert_true(head.headers.contains(("content-type", "text/csv")))
        assert_true(head.headers.contains(("x-fixture-protocol", protocol)))
        if mode == "tls-close" {
          assert_true(head.headers.contains(("connection", "close")))
          assert_false(
            head.headers.any(field => {
              field.0 == "content-length" || field.0 == "transfer-encoding"
            }),
          )
        }
        let route = if tunneled { "connect" } else { "direct" }
        assert_true(head.headers.contains(("x-fixture-route", route)))
      },
      on_chunk=part => {
        assert_eq(heads, 1)
        assert_true(part.length() > 0 && part.length() <= 8192)
        body.write_bytesview(part)
        if !released && body.length() >= 10240 {
          assert_eq(body.to_bytes(), Bytes::make(10240, b'a'))
          let receipt = control.send(
            Request::new(
              verb="GET",
              url=origin + "/client-report/received?mode=" + mode + suffix,
            ),
          )
          assert_eq(receipt.status, 200)
          assert_eq(receipt.body, b"first report piece received")
          released = true
        }
      },
    )
    assert_eq(received.status, 200)
    assert_eq(heads, 1)
    assert_true(released)
    assert_eq(
      body.to_bytes(),
      Bytes::make(10240, b'a') + Bytes::make(10240, b'b'),
    )
    assert_eq(client.pool_size(), 0)
    println(
      (if protected_report {
        "verified protected report "
      } else {
        "verified report "
      }) +
      protocol +
      " " +
      mode +
      (if tunneled { " CONNECT" } else { " direct" }),
    )
  }
}

///|
async test "configured HTTP forward response stream reads a report before peer completion" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  for mode in ["fixed", "chunked"] {
    let client = Client::new()
      .http_forward_proxy(HttpForwardProxy::parse(proxy_url))
      .with_scoped_cookies()
      .proxy_auth("ada", "s3:cret")
      .timeout_ms(5000)
      .max_body_bytes(20480L)
    defer client.close()
    let control = client.timeout_ms(4000)
    let initial = client.send(
      Request::new(verb="GET", url=origin + "/client-report/seed"),
    )
    assert_eq(initial.body, b"report preference seeded")
    assert_eq(initial.header("x-proxy-auth-seen"), Some("yes"))
    let url = origin + "/client-report/download?mode=" + mode
    let body = @buffer.Buffer()
    let mut heads = 0
    let mut released = false
    let received = client.receive_stream(
      Request::new(verb="GET", url~),
      on_head=head => {
        heads += 1
        assert_eq(head.status, 200)
        assert_eq(head.url, url)
        assert_true(head.headers.contains(("x-fixture-route", "forward")))
      },
      on_chunk=part => {
        assert_eq(heads, 1)
        assert_true(part.length() > 0 && part.length() <= 8192)
        body.write_bytesview(part)
        if !released && body.length() >= 10240 {
          assert_eq(body.to_bytes(), Bytes::make(10240, b'a'))
          let receipt = control.send(
            Request::new(
              verb="GET",
              url=origin + "/client-report/received?mode=" + mode,
            ),
          )
          assert_eq(receipt.status, 200)
          assert_eq(receipt.body, b"first report piece received")
          assert_eq(receipt.header("x-proxy-auth-seen"), Some("yes"))
          released = true
        }
      },
    )
    assert_eq(received.status, 200)
    assert_eq(heads, 1)
    assert_true(released)
    assert_eq(
      body.to_bytes(),
      Bytes::make(10240, b'a') + Bytes::make(10240, b'b'),
    )
    let preference = client.send(
      Request::new(verb="GET", url=origin + "/client-report/preference"),
    )
    assert_eq(preference.body, b"theme=dark")
    assert_eq(client.pool_size(), 0)
    println(
      "configured HTTP forward report " +
      mode +
      ": early delivery and exact 20 KiB",
    )
  }
}

///|
async test "direct trusted HTTP response stream delivers an ordinary report before completion" {
  guard @env.get_env_var("SHANHAI_DIRECT_HTTP_REPORT_ORIGIN") is Some(origin) else {
    return
  }
  for mode in ["fixed", "chunked"] {
    let base = Client::new()
      .timeout_ms(5000)
      .max_body_bytes(20480L)
      .proxy_auth("ada", "fixture-proxy")
    let client = if mode == "fixed" { base } else { base.with_scoped_cookies() }
    let url = origin + "/reports/download?mode=" + mode
    let parsed = Url::parse(url)
    client.receive_cookie(parsed, "theme=stored; Path=/")
    assert_eq(client.request_cookie_header(parsed), Some("theme=stored"))
    defer client.close()
    let control = Client::new().timeout_ms(5000)
    defer control.close()
    let body = @buffer.Buffer()
    let mut heads = 0
    let mut received_first = false
    let head = client.receive_stream(
      Request::new(verb="GET", url~).header("aCcEpT", "text/csv"),
      on_head=head => {
        heads += 1
        assert_eq(head.status, 200)
        assert_eq(head.url, url)
        assert_true(head.headers.contains(("content-type", "text/csv")))
      },
      on_chunk=chunk => {
        assert_eq(heads, 1)
        assert_true(chunk.length() > 0 && chunk.length() <= 8192)
        body.write_bytesview(chunk)
        if !received_first && body.length() >= 10240 {
          assert_eq(body.to_bytes(), Bytes::make(10240, b'a'))
          let receipt = control.send(
            Request::new(
              verb="GET",
              url=origin + "/reports/received?mode=" + mode,
            ),
          )
          assert_eq(receipt.status, 200)
          assert_eq(receipt.body, b"first report piece received")
          received_first = true
        }
      },
    )
    assert_eq(head.status, 200)
    assert_eq(heads, 1)
    assert_true(received_first)
    assert_eq(
      body.to_bytes(),
      Bytes::make(10240, b'a') + Bytes::make(10240, b'b'),
    )
    assert_eq(client.request_cookie_header(parsed), Some("theme=stored"))
    assert_eq(client.pool_size(), 0)
  }
  let client = Client::new().timeout_ms(5000).max_body_bytes(0L)
  defer client.close()
  let redirect_url = origin + "/reports/redirect"
  let mut body_calls = 0
  let redirect = client.receive_stream(
    Request::new(verb="GET", url=redirect_url),
    on_chunk=_ => body_calls += 1,
  )
  assert_eq(redirect.status, 303)
  assert_eq(redirect.url, redirect_url)
  assert_true(redirect.headers.contains(("location", "/reports/next")))
  assert_eq(body_calls, 0)
  assert_eq(client.pool_size(), 0)
}
