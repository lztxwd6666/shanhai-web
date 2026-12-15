///|
/// This URL is display data in the query, never a request destination.
let reference_link : String = "https://publisher.example/editions/2026"

///|
async test "a relative redirect preserves a catalog link in the query" {
  let port = port_base() + 116
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string()
    let response = client.send(
      Request::new(verb="GET", url=base + "/library/editions/current"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.text(), reference_link)
    assert_eq(
      response.url,
      base + "/library/reference?catalog=" + reference_link,
    )
  })
}

///|
async test "an absolute-path redirect preserves a catalog link in the query" {
  let port = port_base() + 117
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string()
    let response = client.send(
      Request::new(verb="GET", url=base + "/library/latest"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.text(), reference_link)
    assert_eq(
      response.url,
      base + "/library/reference?catalog=" + reference_link,
    )
  })
}
