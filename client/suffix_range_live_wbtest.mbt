///|
async fn verify_suffix_range(
  client : Client,
  origin : String,
) -> Array[Response] {
  let url = origin + "/range-catalog"
  let first = client.send(Request::new(verb="GET", url~))
  assert_eq(first.status, 200)
  assert_eq(first.body, b"0123456789")
  let small = client.max_body_bytes(4L)
  let suffix = small.send(
    Request::new(verb="GET", url~)
    .header("Range", "bytes=-4")
    .header("Accept", "application/octet-stream"),
  )
  let request = Request::new(verb="GET", url=origin + "/resume-catalog")
  let matched = small.send(
    request.header("Range", "bytes=-4").header("If-Range", "\"current\""),
  )
  for response in [suffix, matched] {
    assert_eq(response.status, 206)
    assert_eq(response.body, b"6789")
    assert_eq(response.header("content-range"), Some("bytes 6-9/10"))
  }
  assert_eq(matched.header("etag"), Some("\"current\""))
  let changed = client.send(
    request.header("If-Range", "\"older\"").header("Range", "bytes=-4"),
  )
  assert_eq(changed.status, 200)
  assert_eq(changed.body, b"0123456789")
  assert_eq(changed.header("content-range"), None)
  assert_eq(changed.header("etag"), Some("\"current\""))
  [first, suffix, matched, changed]
}

///|
async test "default suffix range GET retains verified HTTP/2 session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_suffix_range(client, origin)
  let session = responses[0].header("x-fixture-session")
  assert_true(session is Some(_))
  for i, response in responses {
    assert_eq(response.header("x-fixture-session"), session)
    assert_eq(
      response.header("x-fixture-stream"),
      Some((1 + i * 2).to_string()),
    )
  }
}

///|
async test "default suffix range GET retains negotiated HTTP/1.1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_suffix_range(client, origin)
  let connection = responses[0].header("x-loopback-connection")
  assert_true(connection is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(response.header("x-loopback-connection"), connection)
  }
}

///|
test "default suffix range metadata stays within GET and strong-tag bounds" {
  let get = Request::new(verb="GET", url="https://catalog.example/books")
  let suffix = get.header("Range", "bytes=-4")
  assert_true(
    default_https_request_shape(suffix) is (Get, None, None, [("range", _)]),
  )
  assert_true(
    default_https_request_shape(suffix.header("If-Range", "\"current\""))
    is (Get, None, None, [("range", _), ("if-range", _)]),
  )
  assert_true(
    (Ok(https2_request_shape(suffix)) catch { _ => Err(()) }) is Err(_),
  )
  let head = { ..suffix, verb: "HEAD", }
  for
    rejected in [
      head,
      suffix.header("If-Range", "W/\"current\""),
      get.header("Range", "bytes=-0"),
      get.header("Range", "bytes=-4,0-1"),
    ] {
    assert_true(
      (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}
