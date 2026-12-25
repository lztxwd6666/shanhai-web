///|
async test "verified streaming POST exchange owns both phases of a finite report" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    check_streaming_report_exchange(
      origin,
      protocol,
      ca,
      None,
      protected_report=false,
    )
    check_streaming_report_exchange(
      origin,
      protocol,
      ca,
      None,
      protected_report=true,
    )
  }
}

///|
async test "verified streaming POST exchange through authenticated CONNECT" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    check_streaming_report_exchange(
      origin,
      protocol,
      ca,
      Some(proxy),
      protected_report=false,
    )
    check_streaming_report_exchange(
      origin,
      protocol,
      ca,
      Some(proxy),
      protected_report=true,
    )
  }
}

///|
async test "trusted HTTP forward streaming POST exchange owns both phases" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy) else {
    return
  }
  check_streaming_report_exchange(
    origin,
    "http/1.1",
    "",
    Some(proxy),
    protected_report=false,
    forward=true,
  )
}

///|
async test "verified streaming POST exchange reads H1 report through TLS close-notify direct" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  check_streaming_report_exchange(
    origin,
    "http/1.1",
    ca,
    None,
    protected_report=false,
    close_delimited=true,
  )
}

///|
async test "verified streaming POST exchange reads H1 report through TLS close-notify CONNECT" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  check_streaming_report_exchange(
    origin,
    "http/1.1",
    ca,
    Some(proxy),
    protected_report=false,
    close_delimited=true,
  )
}

///|
async fn check_streaming_report_exchange(
  origin : String,
  protocol : String,
  ca : String,
  proxy : String?,
  protected_report~ : Bool,
  forward~ : Bool = false,
  close_delimited~ : Bool = false,
) -> Unit {
  let base = Client::new().timeout_ms(5000).max_body_bytes(20480L)
  let control_base = Client::new().timeout_ms(4000)
  let base = if forward { base } else { base.tls_root(ca) }
  let control_base = if forward {
    control_base
  } else {
    control_base.tls_root(ca)
  }
  let (client, control) = match proxy {
    Some(proxy) if forward =>
      (
        base
        .http_forward_proxy(HttpForwardProxy::parse(proxy))
        .proxy_auth("ada", "s3:cret"),
        control_base
        .http_forward_proxy(HttpForwardProxy::parse(proxy))
        .proxy_auth("ada", "s3:cret"),
      )
    Some(proxy) =>
      (
        base
        .https_connect_proxy(HttpForwardProxy::parse(proxy))
        .proxy_auth("ada", "s3:cret"),
        control_base
        .https_connect_proxy(HttpForwardProxy::parse(proxy))
        .proxy_auth("ada", "s3:cret"),
      )
    None => (base, control_base)
  }
  let tunneled = !forward && proxy is Some(_)
  defer client.close()
  defer control.close()
  let endpoint = origin +
    (if forward {
      "/exchange-report-forward"
    } else if close_delimited {
      "/exchange-report-close"
    } else if protected_report {
      "/exchange-report-protected"
    } else {
      "/exchange-report"
    })
  let url = if forward { endpoint + "?batch=7" } else { endpoint }
  let request = Request::new(verb="POST", url~)
  let request = if forward {
    request
  } else {
    request.header("Accept", "text/csv")
  }
  let request = if protected_report {
    request.header("Authorization", "Bearer report.v1+/=")
  } else {
    request
  }
  let body = @buffer.Buffer()
  let mut heads = 0
  let mut produced = 0
  let mut released = false
  let received = client.exchange_stream(
    request,
    content_type="text/plain",
    content_length=12L,
    next_chunk=() => {
      produced += 1
      match produced {
        1 => Some(b"first ")
        2 => {
          let first = control.send(
            Request::new(verb="GET", url=endpoint + "/first"),
          )
          assert_eq(first.status, 200)
          assert_eq(first.body, b"first request piece received")
          Some(b"second")
        }
        _ => fail("producer called after its declared length")
      }
    },
    on_head=head => {
      heads += 1
      assert_eq(produced, 2)
      assert_eq(head.status, 200)
      assert_eq(head.url, url)
      assert_true(head.headers.contains(("content-type", "text/csv")))
      assert_true(head.headers.contains(("x-fixture-protocol", protocol)))
      assert_true(head.headers.contains(("x-fixture-request-count", "1")))
      if close_delimited {
        assert_true(head.headers.contains(("connection", "close")))
        assert_false(
          head.headers.any(field => {
            field.0 == "content-length" || field.0 == "transfer-encoding"
          }),
        )
      }
      if protected_report {
        assert_true(head.headers.contains(("x-fixture-protected", "yes")))
      }
      if forward {
        assert_true(head.headers.contains(("x-fixture-forwarded", "yes")))
      }
      if tunneled {
        assert_true(head.headers.contains(("x-fixture-tunnel", "yes")))
      }
    },
    on_chunk=part => {
      assert_eq(heads, 1)
      assert_true(part.length() > 0 && part.length() <= 8192)
      body.write_bytesview(part)
      if !released && body.length() >= 10240 {
        assert_eq(body.to_bytes(), Bytes::make(10240, b'a'))
        let receipt = control.send(
          Request::new(verb="GET", url=endpoint + "/release"),
        )
        assert_eq(receipt.status, 200)
        assert_eq(receipt.body, b"first response piece received")
        released = true
      }
    },
  )
  assert_eq(received.status, 200)
  assert_eq(heads, 1)
  assert_eq(produced, 2)
  assert_true(released)
  assert_eq(
    body.to_bytes(),
    Bytes::make(10240, b'a') + Bytes::make(10240, b'b'),
  )
  assert_eq(client.pool_size(), 0)
  println(
    (if forward {
      "trusted forward streaming report exchange "
    } else if tunneled {
      "CONNECT streaming report exchange "
    } else {
      "direct streaming report exchange "
    }) +
    protocol +
    (if protected_report { " protected" } else { " public" }) +
    (if close_delimited { " TLS close" } else { "" }) +
    ": one POST, early upload and response, exact 20 KiB",
  )
}

///|
async test "direct trusted HTTP streaming POST exchange owns both phases" {
  guard @env.get_env_var("SHANHAI_DIRECT_HTTP_REPORT_ORIGIN") is Some(origin) else {
    return
  }
  for mode in ["fixed", "chunked"] {
    let base = Client::new()
      .timeout_ms(5000)
      .max_body_bytes(20480L)
      .proxy_auth("ada", "fixture-proxy")
    let client = if mode == "fixed" { base } else { base.with_scoped_cookies() }
    let control = Client::new().timeout_ms(5000)
    defer client.close()
    defer control.close()
    let url = origin + "/exchange/report?mode=" + mode
    let parsed = Url::parse(url)
    client.receive_cookie(parsed, "theme=stored; Path=/")
    assert_eq(client.request_cookie_header(parsed), Some("theme=stored"))
    let body = @buffer.Buffer()
    let mut pulls = 0
    let mut heads = 0
    let mut received_first = false
    let head = client.exchange_stream(
      Request::new(verb="POST", url~).header("aCcEpT", "text/csv"),
      content_type="text/plain",
      content_length=12L,
      next_chunk=() => {
        pulls += 1
        match pulls {
          1 => Some(b"first ")
          2 => {
            let first = control.send(
              Request::new(
                verb="GET",
                url=origin + "/exchange/first?mode=" + mode,
              ),
            )
            assert_eq(first.status, 200)
            assert_eq(first.body, b"first request piece received")
            Some(b"second")
          }
          _ => fail("producer called after its declared length")
        }
      },
      on_head=head => {
        heads += 1
        assert_eq(pulls, 2)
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
              url=origin + "/exchange/release?mode=" + mode,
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
    assert_eq(pulls, 2)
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
  let redirect_url = origin + "/exchange/redirect"
  let mut pulls = 0
  let mut chunks = 0
  let head = client.exchange_stream(
    Request::new(verb="POST", url=redirect_url),
    content_type="text/plain",
    content_length=4L,
    next_chunk=() => {
      pulls += 1
      assert_eq(pulls, 1)
      Some(b"save")
    },
    on_chunk=_ => chunks += 1,
  )
  assert_eq(head.status, 303)
  assert_eq(head.url, redirect_url)
  assert_true(head.headers.contains(("location", "/exchange/next")))
  assert_eq(pulls, 1)
  assert_eq(chunks, 0)
  assert_eq(client.pool_size(), 0)
}
