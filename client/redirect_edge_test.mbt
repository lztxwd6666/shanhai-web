///|
async test "a 302 redirect rewrites a POST to a bodyless GET" {
  let port = port_base() + 120
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(
        verb="POST",
        url="http://127.0.0.1:\{port.to_string()}/redirect-post",
      )
      .header("Content-Type", "text/plain")
      .body(b"payload"),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
    assert_true(response.url.has_suffix("/hello"))
  })
}

///|
async test "a redirect to a non-http scheme is rejected" {
  let port = port_base() + 121
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let refused = try {
      ignore(
        client.send(
          Request::new(
            verb="GET",
            url="http://127.0.0.1:\{port.to_string()}/redirect-mailto",
          ),
        ),
      )
      false
    } catch {
      ClientError::BadRedirect(message) => message.contains("mailto")
      _ => false
    }
    assert_true(refused)
  })
}

///|
async test "a redirect loop stops at the configured hop cap" {
  let port = port_base() + 122
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let refused = try {
      ignore(
        client.send(
          Request::new(
            verb="GET",
            url="http://127.0.0.1:\{port.to_string()}/redirect-loop",
          ),
        ),
      )
      false
    } catch {
      ClientError::TooManyRedirects => true
      _ => false
    }
    assert_true(refused)
  })
}

///|
async test "client sends ordinary and extension verbs" {
  let port = port_base() + 123
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let url = "http://127.0.0.1:\{port.to_string()}/hello"
    let head = client.send(Request::new(verb="HEAD", url~)) catch {
      _ => fail("head")
    }
    assert_eq(head.status, 200)
    let options = client.send(Request::new(verb="OPTIONS", url~)) catch {
      _ => fail("options")
    }
    assert_eq(options.status, 204)
    for verb in ["PUT", "PATCH", "DELETE", "PROPFIND"] {
      let response = client.send(Request::new(verb~, url~)) catch {
        _ => fail(verb)
      }
      assert_eq(response.status, 405)
    }
  })
}
