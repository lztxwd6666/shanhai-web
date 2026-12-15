///|
test "an absolute URL can carry a query at the root without a slash" {
  let url = Url::parse("https://example.test?view=jazz/pop#today")
  assert_eq(url.host, "example.test")
  assert_eq(url.authority, "example.test")
  assert_eq(url.port, 443)
  assert_eq(url.path, "/")
  assert_eq(url.query, "view=jazz/pop")
}

///|
test "a fragment following a port does not become part of the authority" {
  let url = Url::parse("https://example.test:8443#catalog")
  assert_eq(url.host, "example.test")
  assert_eq(url.authority, "example.test:8443")
  assert_eq(url.port, 8443)
  assert_eq(url.path, "/")
  assert_eq(url.query, "")
}

///|
async test "client sends a pathless root query to the local server" {
  let port = port_base() + 109
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string()
    let response = client.send(
      Request::new(verb="GET", url=base + "?view=compact#latest"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.text(), "compact")
    assert_eq(response.url, base + "/?view=compact")
    let response = client.send(Request::new(verb="GET", url=base + "#latest"))
    assert_eq(response.status, 200)
    assert_eq(response.text(), "full")
    assert_eq(response.url, base + "/")
  })
}
