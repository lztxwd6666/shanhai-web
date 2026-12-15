///|
async test "a query-only calendar redirect preserves the time" {
  let port = port_base() + 110
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let url = "http://127.0.0.1:" + port.to_string() + "/schedule"
    let response = client.send(Request::new(verb="GET", url~))
    assert_eq(response.status, 200)
    assert_eq(response.text(), "12:30")
    assert_eq(response.url, url + "?at=12:30")
  })
}

///|
async test "a relative calendar redirect with a time reaches the sibling page" {
  let port = port_base() + 111
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string() + "/calendar"
    let response = client.send(Request::new(verb="GET", url=base + "/today"))
    assert_eq(response.status, 200)
    assert_eq(response.text(), "08:45")
    assert_eq(response.url, base + "/summary?at=08:45")
  })
}
