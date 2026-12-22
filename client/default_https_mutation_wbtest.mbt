///|
test "default PUT keeps buffered upload bounds and explicit helper scope" {
  let req = Request::new(verb="PUT", url="https://catalog.example/books/7")
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{}")
  assert_true(
    default_https_request_shape(req)
    is (Put, Some((_, "application/json")), Some("text/plain"), []),
  )
  assert_true((Ok(https2_request_shape(req)) catch { _ => Err(()) }) is Err(_))
  for
    invalid in [
      { ..req, body: b"", },
      { ..req, body: Bytes::make(32769, b'x'), },
      { ..req, headers: [("Accept", "text/plain")], },
    ] {
    assert_true(
      (Ok(default_https_request_shape(invalid)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}

///|
test "default PATCH and DELETE keep direct request shapes bounded" {
  let patch = Request::new(verb="PATCH", url="https://catalog.example/books/9")
    .header("Content-Type", "application/json")
    .body(b"{}")
  let remove = Request::new(verb="DELETE", url=patch.url).header(
    "Accept", "text/plain",
  )
  assert_true(default_https_request_shape(patch) is (Patch, Some(_), None, []))
  assert_true(
    default_https_request_shape(remove)
    is (Delete, None, Some("text/plain"), []),
  )
  for request in [patch, remove] {
    assert_true(
      (Ok(https2_request_shape(request)) catch { _ => Err(()) }) is Err(_),
    )
  }
  for
    request in [
      { ..patch, body: b"", },
      { ..patch, body: Bytes::make(32769, b'x'), },
      remove.body(b"{}"),
      remove.header("Content-Type", "application/json"),
    ] {
    assert_true(
      (Ok(default_https_request_shape(request)) catch { _ => Err(()) })
      is Err(_),
    )
  }
}

///|
async fn replace_catalog_entry(
  client : Client,
  origin : String,
  id~ : Int32 = 7,
) -> Response {
  let url = origin + "/catalog-replacement/" + id.to_string()
  let result = client.send(
    Request::new(verb="PUT", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{\"title\":\"Atlas 2\"}"),
  )
  assert_eq(result.status, 200)
  assert_eq(result.body, b"replaced Atlas 2")
  assert_eq(result.url, url)
  result
}

///|
async test "default buffered PUT reaches pooled and sequential HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let result = replace_catalog_entry(
      client,
      origin,
      id=if idle > 0 { 7 } else { 8 },
    )
    assert_eq(result.header("x-fixture-stream"), Some("1"))
    assert_true(result.header("x-fixture-session") is Some(_))
    let follow = mux_get(client, result.url)
    assert_eq(follow.status, 200)
    assert_eq(follow.body, b"{\"title\":\"Atlas 2\"}")
    if idle > 0 {
      assert_eq(
        follow.header("x-fixture-session"),
        result.header("x-fixture-session"),
      )
      assert_eq(follow.header("x-fixture-stream"), Some("3"))
    }
  }
}

///|
async test "default buffered PUT reaches negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let result = replace_catalog_entry(client, origin)
  assert_eq(result.header("x-loopback-alpn"), Some("http/1.1"))
  let follow = mux_get(client, result.url)
  assert_eq(follow.status, 200)
  assert_eq(follow.body, b"{\"title\":\"Atlas 2\"}")
  assert_eq(
    follow.header("x-loopback-connection"),
    result.header("x-loopback-connection"),
  )
}

///|
async fn edit_catalog_then_delete(
  client : Client,
  origin : String,
  id~ : Int32 = 9,
) -> Array[Response] {
  let url = origin + "/catalog-edit/" + id.to_string()
  let start = mux_get(client, url)
  assert_eq(start.status, 200)
  assert_eq(start.body, b"{\"title\":\"Original\",\"edition\":2}")
  let patched = client.send(
    Request::new(verb="PATCH", url~)
    .header("Content-Type", "application/json")
    .body(b"{\"title\":\"Revised\"}"),
  )
  assert_eq(patched.status, 200)
  assert_eq(patched.body, b"{\"title\":\"Revised\",\"edition\":2}")
  let saved = mux_get(client, url)
  assert_eq(saved.status, 200)
  assert_eq(saved.body, patched.body)
  let removed = client.send(
    Request::new(verb="DELETE", url~).header("Accept", "text/plain"),
  )
  assert_eq(removed.status, 204)
  assert_eq(removed.body, b"")
  let absent = mux_get(client, url)
  assert_eq(absent.status, 404)
  assert_eq(absent.body, b"")
  [start, patched, saved, removed, absent]
}

///|
async test "default catalog PATCH and DELETE over pooled and sequential HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let responses = edit_catalog_then_delete(
      client,
      origin,
      id=if idle > 0 { 9 } else { 10 },
    )
    for i, response in responses {
      assert_true(response.header("x-fixture-session") is Some(_))
      assert_eq(
        response.header("x-fixture-stream"),
        Some(if idle > 0 { (1 + i * 2).to_string() } else { "1" }),
      )
      if idle > 0 {
        assert_eq(
          response.header("x-fixture-session"),
          responses[0].header("x-fixture-session"),
        )
      }
    }
  }
}

///|
async test "default catalog PATCH and DELETE over negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let responses = edit_catalog_then_delete(client, origin)
  assert_true(responses[0].header("x-loopback-connection") is Some(_))
  for response in responses {
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(
      response.header("x-loopback-connection"),
      responses[0].header("x-loopback-connection"),
    )
  }
}
