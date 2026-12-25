///|
async fn verify_localized_head(
  client : Client,
  origin : String,
) -> Array[Response] {
  let first = localized_catalog(client, origin)
  let tag = first.header("etag").unwrap()
  let request = Request::new(verb="HEAD", url=origin + "/localized-catalog").header(
    "Accept", "text/plain",
  )
  let bounded = client.max_body_bytes(0L)
  let head = bounded.send(request.header("Accept-Language", "fr-CA"))
  let checked = bounded.send(
    request.header("If-None-Match", tag).header("Accept-Language", "fr-CA"),
  )
  assert_eq(head.status, 200)
  assert_eq(checked.status, 304)
  for response in [head, checked] {
    assert_eq(response.body, b"")
    assert_eq(response.header("x-localized-method"), Some("HEAD"))
    assert_eq(response.header("content-language"), Some("fr-CA"))
    assert_eq(response.header("vary"), Some("Accept-Language"))
    assert_eq(response.header("content-length"), Some("6"))
    assert_eq(response.header("etag"), Some(tag))
  }
  [first, head, checked]
}

///|
async test "default localized HEAD retains verified HTTP/2 session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_localized_head(client, origin)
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
async test "default localized HEAD retains negotiated HTTP/1.1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_localized_head(client, origin)
  let connection = responses[0].header("x-loopback-connection")
  assert_true(connection is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(response.header("x-loopback-connection"), connection)
  }
}

///|
test "default HEAD language selection stays within its bounded metadata shape" {
  let head = Request::new(verb="HEAD", url="https://catalog.example/books")
  let french = head.header("Accept-Language", "fr-CA")
  let tag = "\"fr-1\""
  let tagged = head.header("If-None-Match", tag)
  assert_true(
    default_https_request_shape(french)
    is (Head, None, None, [("accept-language", _)]),
  )
  assert_true(
    default_https_request_shape(french.header("If-None-Match", tag))
    is (Head, None, None, [("accept-language", _), ("if-none-match", _)]),
  )
  assert_true(
    default_https_request_shape(tagged.header("Accept-Language", "fr-CA"))
    is (Head, None, None, [("if-none-match", _), ("accept-language", _)]),
  )
  assert_true(
    (Ok(https2_request_shape(french)) catch { _ => Err(()) }) is Err(_),
  )
  for
    rejected in [
      french.header("Accept-Language", "en"),
      french.header("If-Modified-Since", "Tue, 15 Dec 2026 10:00:00 GMT"),
      french.header("Range", "bytes=0-1"),
      head.header("Accept-Language", "fr-CA, en"),
    ] {
    assert_true(
      (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}
