///|
async fn verify_protected_upload(
  client : Client,
  origin : String,
  protocol : String,
  proxied : Bool,
) -> Unit {
  let readback = Request::new(
    verb="GET",
    url=origin + "/protected-upload-receipt",
  )
  let warm = if proxied {
    None
  } else {
    let response = client.send(readback)
    assert_eq(response.status, 200)
    assert_eq(response.body, b"unsaved")
    response.header("x-fixture-connection")
  }
  let request = Request::new(verb="POST", url=origin + "/protected-upload")
    .header("Accept", "text/plain")
    .header("Authorization", "Bearer fixture.upload_v1~=")
  let mut pulls = 0
  let producer : async () -> Bytes? = () => {
    pulls += 1
    match pulls {
      1 => Some(b"first ")
      2 => Some(b"second")
      3 if proxied => None
      _ => fail("unexpected upload pull")
    }
  }
  let saved = if proxied {
    client.send_stream(request, content_type="text/plain", next_chunk=producer)
  } else {
    client.send_upload(
      request,
      content_type="text/plain",
      content_length=12L,
      next_chunk=producer,
    )
  }
  assert_eq(pulls, if proxied { 3 } else { 2 })
  if proxied {
    assert_eq(saved.status, 303)
    assert_eq(saved.body, b"")
    assert_eq(saved.header("location"), Some("/protected-upload-receipt"))
  } else {
    assert_eq(saved.status, 201)
    assert_eq(saved.body, b"protected upload saved")
  }
  let receipt = client.send(readback)
  assert_eq(receipt.status, 200)
  assert_eq(receipt.body, b"first second")
  let connection = saved.header("x-fixture-connection").unwrap()
  let next = receipt.header("x-fixture-connection").unwrap()
  for response in [saved, receipt] {
    assert_eq(response.header("x-fixture-protocol"), Some(protocol))
    assert_eq(
      response.header("x-fixture-route"),
      Some(if proxied { "connect" } else { "direct" }),
    )
  }
  if proxied {
    assert_true(connection != next)
    assert_eq(client.pool_size(), 0)
  } else {
    assert_eq(warm, Some(connection))
    assert_eq(connection, next)
  }
}

///|
async test "default streaming bearer verified HTTPS HTTP1 upload" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  verify_protected_upload(client, origin, "http/1.1", false)
}

///|
async test "default streaming bearer verified HTTPS HTTP2 upload" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  verify_protected_upload(client, origin, "h2", false)
}

///|
async test "default streaming bearer authenticated CONNECT HTTP1 upload" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  verify_protected_upload(client, origin, "http/1.1", true)
}

///|
async test "default streaming bearer authenticated CONNECT HTTP2 upload" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  verify_protected_upload(client, origin, "h2", true)
}

///|
test "protected upload metadata keeps the legacy Accept-only validator" {
  let request = Request::new(verb="POST", url="https://localhost/report")
    .header("Accept", "text/plain")
    .header("Authorization", "Bearer fixture.upload_v1~=")
  assert_eq(
    exchange_stream_headers(request),
    (Some("text/plain"), Some("Bearer fixture.upload_v1~=")),
  )
  // The cleartext and explicit H2-only upload paths still call this validator.
  assert_true((Ok(h2_upload_accept(request)) catch { _ => Err(()) }) is Err(_))
}
