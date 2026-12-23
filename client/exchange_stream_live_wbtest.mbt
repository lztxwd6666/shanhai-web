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
async fn check_streaming_report_exchange(
  origin : String,
  protocol : String,
  ca : String,
  proxy : String?,
  protected_report~ : Bool,
) -> Unit {
  let base = Client::new().tls_root(ca).timeout_ms(5000).max_body_bytes(20480L)
  let control_base = Client::new().tls_root(ca).timeout_ms(4000)
  let (client, control) = match proxy {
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
  let tunneled = proxy is Some(_)
  defer client.close()
  defer control.close()
  let url = origin +
    (if protected_report {
      "/exchange-report-protected"
    } else {
      "/exchange-report"
    })
  let request = Request::new(verb="POST", url~).header("Accept", "text/csv")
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
          let first = control.send(Request::new(verb="GET", url=url + "/first"))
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
      if protected_report {
        assert_true(head.headers.contains(("x-fixture-protected", "yes")))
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
          Request::new(verb="GET", url=url + "/release"),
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
    (if tunneled {
      "CONNECT streaming report exchange "
    } else {
      "direct streaming report exchange "
    }) +
    protocol +
    (if protected_report { " protected" } else { " public" }) +
    ": one POST, early upload and response, exact 20 KiB",
  )
}
