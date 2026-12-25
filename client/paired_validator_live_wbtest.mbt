///|
async fn verify_paired_cache_validators(
  client : Client,
  origin : String,
) -> Array[Response] {
  let url = origin + "/paired-catalog"
  let initial = client.send(Request::new(verb="GET", url~))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"books")
  let tag = initial.header("etag").unwrap()
  let date = initial.header("last-modified").unwrap()
  // An older date does not override a matching ETag.
  let checked = client.send(
    Request::new(verb="GET", url~)
    .header("If-Modified-Since", "Mon, 14 Dec 2026 10:00:00 GMT")
    .header("If-None-Match", tag),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.body, b"")
  assert_eq(checked.header("x-validated-pair"), Some("matching-etag"))
  // A current date does not override a stale ETag. HEAD still reads no body.
  let changed = client
    .max_body_bytes(0L)
    .send(
      Request::new(verb="HEAD", url~)
      .header("If-None-Match", "\"books-v1\"")
      .header("If-Modified-Since", date),
    )
  assert_eq(changed.status, 200)
  assert_eq(changed.body, b"")
  assert_eq(changed.header("x-validated-pair"), Some("stale-etag"))
  for response in [checked, changed] {
    assert_eq(response.header("content-length"), Some("5"))
    assert_eq(response.header("etag"), Some(tag))
    assert_eq(response.header("last-modified"), Some(date))
  }
  [initial, checked, changed]
}

///|
async test "default paired cache validators retain verified HTTP/2 session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_paired_cache_validators(client, origin)
  let original = responses[0].header("x-fixture-session")
  assert_true(original is Some(_))
  for i, response in responses {
    assert_eq(response.header("x-fixture-session"), original)
    assert_eq(
      response.header("x-fixture-stream"),
      Some((1 + i * 2).to_string()),
    )
  }
}

///|
async test "default paired cache validators retain negotiated HTTP/1.1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = verify_paired_cache_validators(client, origin)
  let original = responses[0].header("x-loopback-connection")
  assert_true(original is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-connection"), original)
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
  }
}

///|
test "default cache validator pair remains bounded and explicit helper unchanged" {
  let date = "Tue, 15 Dec 2026 10:00:00 GMT"
  let tag = "\"books-v2\""
  for verb in ["GET", "HEAD"] {
    let request = Request::new(verb~, url="https://catalog.example/books")
    let date_first = request
      .header("If-Modified-Since", date)
      .header("If-None-Match", tag)
    let tag_first = request
      .header("If-None-Match", tag)
      .header("If-Modified-Since", date)
    assert_true(
      default_https_request_shape(date_first)
      is (_, None, None, [("if-modified-since", _), ("if-none-match", _)]),
    )
    assert_true(
      default_https_request_shape(tag_first)
      is (_, None, None, [("if-none-match", _), ("if-modified-since", _)]),
    )
    for pair in [date_first, tag_first] {
      assert_true(
        (Ok(https2_request_shape(pair)) catch { _ => Err(()) }) is Err(_),
      )
      for
        rejected in [
          pair.header("If-None-Match", tag),
          pair.header("If-Modified-Since", date),
          pair.header("Accept-Language", "fr-CA"),
          pair.header("Range", "bytes=0-1"),
        ] {
        assert_true(
          (Ok(default_https_request_shape(rejected)) catch { _ => Err(()) })
          is Err(_),
        )
      }
    }
  }
}
