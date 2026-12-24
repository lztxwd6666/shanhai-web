///|
test "redirects with an authority resolve dot segments only in the path" {
  let base = Url::parse("https://catalog.test/releases/index")
  let suffix = "/one/../v2//./%2e/book?link=/old/../guide#part"
  let target = "/v2//%2e/book?link=/old/../guide"
  for prefix in ["https://archive.test:8443", "//archive.test:8443"] {
    assert_eq(
      resolve_redirect(base, prefix + suffix),
      "https://archive.test:8443" + target,
    )
  }
  assert_eq(
    resolve_redirect(base, "//archive.test?link=/old/../guide#part"),
    "https://archive.test?link=/old/../guide",
  )
}

///|
async test "default HTTPS follows both authority redirects to exact catalog targets" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let response = client.send(
    Request::new(verb="GET", url=origin + "/archive-reference/latest"),
  )
  assert_eq(response.status, 200)
  assert_eq(response.text(), "archive entry")
  assert_eq(response.url, origin + "/archive-reference/%2e/book?ref=../guide")
}

///|
test "DNS host case alone does not change a redirect origin" {
  let base = Url::parse("https://catalog.test/first")
  let mixed = Url::parse("https://CATALOG.test:443/second")
  assert_true(same_origin(base, mixed))
  assert_eq(mixed.authority, "CATALOG.test")
  let system = Client::new()
  let private_ca = system.tls_root("fixture.pem")
  assert_eq(system.mux_pool_key(base), system.mux_pool_key(mixed))
  assert_true(system.mux_pool_key(base) != private_ca.mux_pool_key(mixed))
  assert_false(
    same_origin(
      Url::parse("http://[fe80::1%25enA]/"),
      Url::parse("http://[fe80::1%25ena]/"),
    ),
  )
  for
    other in [
      "https://catalog.test.:443/second", "https://other.test:443/second", "https://catalog.test:8443/second",
      "http://catalog.test:443/second",
    ] {
    assert_false(same_origin(base, Url::parse(other)))
  }
}

///|
async test "default HTTPS keeps a request ID across a DNS spelling redirect" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let response = client.send(
    Request::new(verb="GET", url=origin + "/archive-reference/case-start").header(
      "X-Request-Id", "catalog.edition-42",
    ),
  )
  assert_eq(response.status, 200)
  assert_eq(response.text(), "catalog.edition-42")
  let port = Url::parse(origin).port
  assert_eq(
    response.url,
    "https://LOCALHOST:" + port.to_string() + "/archive-reference/case-result",
  )
}
