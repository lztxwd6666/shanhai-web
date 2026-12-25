///|
async test "direct plain HTTP keeps only remaining preferences after Max-Age zero" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(5000)
  defer client.close()
  for
    (path, body) in [
      ("/catalog-default/setup", "preference saved"),
      ("/catalog-cookie/setup", "preference saved"),
      ("/catalog-cookie/list", "layout=compact; theme=light"),
      ("/catalog-cookie/clear", "preference saved"),
      ("/catalog-cookie/list", "layout=compact"),
    ] {
    let response = client.send(Request::new(verb="GET", url=origin + path))
    assert_eq(response.status, 200)
    assert_eq(response.text(), body)
  }
  assert_eq(client.cookies[Url::parse(origin).host], ["layout=compact"])
}
