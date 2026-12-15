///|
test "URL parsing canonicalizes HTTP scheme case" {
  let url = Url::parse("HtTpS://catalog.example/editions")
  assert_eq(url.scheme, "https")
  assert_eq(url.host, "catalog.example")
  assert_eq(url.port, 443)
  assert_eq(url.path, "/editions")
}

///|
async test "a mixed-case HTTP URL can be sent to the local server" {
  let port = port_base() + 118
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let target = "127.0.0.1:" + port.to_string() + "/hello"
    let response = client.send(Request::new(verb="GET", url="HTTP://" + target))
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
    assert_eq(response.url, "http://" + target)
  })
}

///|
async test "a same-origin redirect accepts a mixed-case HTTP scheme" {
  let port = port_base() + 119
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string()
    let response = client.send(
      Request::new(verb="GET", url=base + "/redirect-mixed-case"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
    assert_eq(response.url, base + "/hello")
  })
}
