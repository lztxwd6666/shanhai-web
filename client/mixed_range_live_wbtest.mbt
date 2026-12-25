///|
async fn verify_mixed_range(
  client : Client,
  origin : String,
) -> Array[Response] {
  let url = origin + "/range-catalog"
  let initial = client.send(Request::new(verb="GET", url~))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"0123456789")
  let closed = client
    .max_body_bytes(3L)
    .send(Request::new(verb="GET", url~).header("Range", "bYtEs=2-4"))
  assert_eq(closed.status, 206)
  assert_eq(closed.body, b"234")
  assert_eq(closed.header("content-range"), Some("bytes 2-4/10"))
  assert_eq(closed.header("x-fixture-range"), Some("bYtEs=2-4"))
  let suffix = client
    .max_body_bytes(4L)
    .send(
      Request::new(verb="GET", url=origin + "/resume-catalog")
      .header("If-Range", "\"current\"")
      .header("Range", "BYTES=-4"),
    )
  assert_eq(suffix.status, 206)
  assert_eq(suffix.body, b"6789")
  assert_eq(suffix.header("content-range"), Some("bytes 6-9/10"))
  assert_eq(suffix.header("etag"), Some("\"current\""))
  assert_eq(suffix.header("x-fixture-range"), Some("BYTES=-4"))
  [initial, closed, suffix]
}

///|
async test "default mixed-case range GET retains verified HTTP/2 session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_mixed_range(client, origin)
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
async test "default mixed-case range GET retains negotiated HTTP/1.1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_mixed_range(client, origin)
  let connection = responses[0].header("x-loopback-connection")
  assert_true(connection is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(response.header("x-loopback-connection"), connection)
  }
}

///|
test "mixed-case range unit keeps the negotiated GET boundary" {
  let get = Request::new(verb="GET", url="https://localhost/catalog")
  let mixed = get.header("Range", "bYtEs=2-4")
  assert_true(
    default_https_request_shape(mixed)
    is (Get, None, None, [("range", "bYtEs=2-4")]),
  )
  let paired = get.header("Range", "BYTES=-4").header("If-Range", "\"current\"")
  assert_true(
    default_https_request_shape(paired)
    is (Get, None, None, [("range", "BYTES=-4"), ("if-range", _)]),
  )
  assert_true(
    (Ok(https2_request_shape(mixed)) catch { _ => Err(()) }) is Err(_),
  )
  let head = { ..mixed, verb: "HEAD", }
  assert_true(
    (Ok(default_https_request_shape(head)) catch { _ => Err(()) }) is Err(_),
  )
}
