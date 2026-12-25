///|
test "HTTP/2 and HTTP/3 omit response Connection-nominated hop fields" {
  let response = @web.Response::text("fast")
    .header("Connection", "X-Demo-Hop")
    .header("Connection", "keep-alive, x-Other-Hop")
    .header("x-demo-hop", "local note")
    .header("X-Other-Hop", "local preference")
    .header("X-Demo-Receipt", "visible")
    .header("Content-Length", "4")
    .header("Date", "Sun, 06 Nov 1994 08:49:37 GMT")
    .set_cookie("theme=dark; Path=/")
  let (status, h2) = response_head(response)
  assert_eq(status, 200)
  let (h3, h3_status) = h3_response_head(response)
  assert_eq(h3_status, 200)
  let expected = [
    ("content-type", "text/plain; charset=utf-8"),
    ("x-demo-receipt", "visible"),
    ("content-length", "4"),
    ("date", "Sun, 06 Nov 1994 08:49:37 GMT"),
    ("set-cookie", "theme=dark; Path=/"),
  ]
  let h2 = h2.map(f => (@util.to_lower(f.name), f.value))
  let h3 = h3.filter(f => f.0 != ":status")
  for fields in [h2, h3] {
    assert_eq(fields.length(), expected.length())
    for field in expected {
      assert_true(fields.contains(field), msg="missing \{field.0}")
    }
  }
  // Header construction for a multiplexed connection must not change the
  // application's original response, including its HTTP/1.x hop options.
  assert_eq(response.inner().headers().get_all("Connection").length(), 2)
  assert_eq(response.inner().headers().get("X-Demo-Hop"), Some("local note"))
}
