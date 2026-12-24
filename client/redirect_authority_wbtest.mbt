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
