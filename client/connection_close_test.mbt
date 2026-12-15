///|
async test "a completed response with Connection close is not pooled" {
  let port = port_base() + 112
  with_server(port, async fn() {
    let client = Client::new().timeout_ms(1000)
    defer client.close()
    let url = "http://127.0.0.1:" + port.to_string() + "/finished"
    let response = client.send(Request::new(verb="GET", url~))
    assert_eq(response.status, 200)
    assert_eq(response.text(), "finished")
    assert_true(
      @http.ascii_eq_ignore_case(
        response.header("Connection").unwrap_or(""),
        "close",
      ),
    )
    assert_eq(client.pool_size(), 0)
  })
}

///|
async test "a post opens a new connection after the server explicitly closes" {
  let port = port_base() + 113
  with_server(port, async fn() {
    let client = Client::new().timeout_ms(1000)
    defer client.close()
    let base = "http://127.0.0.1:" + port.to_string()
    let finished = client.send(Request::new(verb="GET", url=base + "/finished"))
    assert_eq(finished.text(), "finished")
    let response = client.send(
      Request::new(verb="POST", url=base + "/echo").body(b"ordinary update"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.body, b"ordinary update")
  })
}
