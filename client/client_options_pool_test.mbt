///|
async test "closing the timeout variant clears the shared idle pool" {
  let port = port_base() + 114
  with_server(port, async fn() {
    let base = Client::new()
    defer base.close()
    let fast = base.timeout_ms(1000)
    let small = base.max_body_bytes(128L)
    let url = "http://127.0.0.1:" + port.to_string() + "/hello"
    let response = fast.send(Request::new(verb="GET", url~))
    assert_eq(response.text(), "hi")
    assert_eq(base.pool_size(), 1)
    assert_eq(small.pool_size(), 1)
    fast.close()
    assert_eq(fast.pool_size(), 0)
    assert_eq(base.pool_size(), 0)
    assert_eq(small.pool_size(), 0)
  })
}

///|
async test "a remaining client variant reconnects after its peer closes the pool" {
  let port = port_base() + 115
  with_server(port, async fn() {
    let base = Client::new()
    defer base.close()
    let bounded = base.max_body_bytes(128L)
    let origin = "http://127.0.0.1:" + port.to_string()
    let warmed = base.send(Request::new(verb="GET", url=origin + "/hello"))
    assert_eq(warmed.text(), "hi")
    bounded.close()
    let updated = base.send(
      Request::new(verb="POST", url=origin + "/echo").body(b"note"),
    )
    assert_eq(updated.status, 200)
    assert_eq(updated.body, b"note")
  })
}
