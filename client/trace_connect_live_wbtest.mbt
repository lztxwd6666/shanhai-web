///|
async fn verify_trace_connect_receipt(
  origin : String,
  proxy_url : String,
  ca : String,
  protocol : String,
) -> Unit {
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let trace = "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"
  let response = client.send(
    Request::new(verb="GET", url=origin + "/trace-catalog/alias")
    .header("Accept", "text/plain")
    .header("TrAcEpArEnT", trace),
  )
  assert_eq(response.status, 200)
  assert_eq(response.url, origin + "/trace-catalog/receipt")
  assert_eq(response.body, b"traced catalog receipt")
  assert_eq(response.header("x-fixture-traceparent"), Some(trace))
  assert_eq(response.header("x-fixture-protocol"), Some(protocol))
  assert_eq(response.header("x-fixture-route"), Some("two tunnels"))
  let metadata = client
    .max_body_bytes(0L)
    .send(
      Request::new(verb="HEAD", url=origin + "/trace-catalog/head")
      .header("Accept", "text/plain")
      .header("traceparent", trace),
    )
  assert_eq(metadata.status, 200)
  assert_eq(metadata.body, b"")
  assert_eq(metadata.header("x-fixture-traceparent"), Some(trace))
  assert_eq(metadata.header("x-fixture-protocol"), Some(protocol))
  let foreign = Ok(
    client.send(
      Request::new(verb="GET", url=origin + "/trace-catalog/foreign")
      .header("Accept", "text/plain")
      .header("traceparent", trace),
    ),
  ) catch {
    err => Err(err)
  }
  assert_true(foreign is Err(BadRedirect(_)))
  assert_eq(client.pool_size(), 0)
}

///|
async test "default traceparent reaches verified CONNECT HTTP1 receipt" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  verify_trace_connect_receipt(origin, proxy_url, ca, "http/1.1")
}

///|
async test "default traceparent reaches verified CONNECT HTTP2 receipt" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  verify_trace_connect_receipt(origin, proxy_url, ca, "h2")
}

///|
test "CONNECT trace context retains existing canonical metadata bounds" {
  let trace = "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"
  let request = Request::new(verb="GET", url="https://localhost/catalog").header(
    "traceparent", trace,
  )
  assert_true(
    default_https_request_shape(request)
    is (Get, None, None, [("traceparent", _)]),
  )
  assert_true(
    (Ok(https2_request_shape(request)) catch { _ => Err(()) }) is Err(_),
  )
  for
    rejected in [
      request.header("traceparent", trace),
      { ..request, verb: "POST", },
      request.header("tracestate", "fixture=example"),
    ] {
    assert_true(
      (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}
