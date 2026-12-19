///|
async test "one-shot HTTPS2 validates origin, limits, shape, cookies, and trust before dialing" {
  let get : (String) -> Request = fn(url) { Request::new(verb="GET", url~) }
  for
    url in [
      "http://catalog.example/books", "https://127.0.0.1/books", "https://bad_host.example/books",
    ] {
    let refused = try {
      ignore(Client::new().send_https2(get(url)))
      false
    } catch {
      ClientError::BadUrl(message) =>
        message == "HTTPS HTTP/2 requires a DNS origin"
      _ => false
    }
    assert_true(refused, msg=url)
  }
  for
    url in [
      "https://catalog.example:0/books", "https://catalog.example:70000/books",
    ] {
    let refused = try {
      ignore(Client::new().send_https2(get(url)))
      false
    } catch {
      ClientError::BadUrl(message) =>
        message == "HTTPS HTTP/2 requires a port between 1 and 65535"
      _ => false
    }
    assert_true(refused, msg=url)
  }
  let ok_url = "https://catalog.example/books"
  for client in [Client::new().timeout_ms(0), Client::new().max_body_bytes(-1L)] {
    let refused = try {
      ignore(client.send_https2(get(ok_url)))
      false
    } catch {
      ClientError::Io(message) =>
        message == "unsupported one-shot HTTPS HTTP/2 limits"
      _ => false
    }
    assert_true(refused)
  }
  let get_header = try {
    ignore(
      Client::new().send_https2(
        Request::new(verb="GET", url=ok_url).header("X-Test", "1"),
      ),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message ==
      "HTTPS HTTP/2 GET and HEAD accept only one bounded Accept field"
    _ => false
  }
  assert_true(get_header)
  let post_shape = try {
    ignore(Client::new().send_https2(Request::new(verb="POST", url=ok_url)))
    false
  } catch {
    ClientError::Io(message) =>
      message == "HTTPS HTTP/2 POST requires one valid Content-Type"
    _ => false
  }
  assert_true(post_shape)
  let oversized_post = try {
    ignore(
      Client::new().send_https2(
        Request::new(verb="POST", url=ok_url)
        .header("Content-Type", "text/plain")
        .body(Bytes::make(32769, b'x')),
      ),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message == "unsupported one-shot HTTPS HTTP/2 request"
    _ => false
  }
  assert_true(oversized_post)
  let duplicate_post = try {
    ignore(
      Client::new().send_https2(
        Request::new(verb="POST", url=ok_url)
        .header("Content-Type", "text/plain")
        .header("content-type", "text/plain")
        .body(b"x"),
      ),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message ==
      "HTTPS HTTP/2 POST requires Content-Type and allows one optional Accept"
    _ => false
  }
  assert_true(duplicate_post)
  let cookied = Client::new()
  cookied.store_cookie("catalog.example", "a=b")
  let cookie_refused = try {
    ignore(cookied.send_https2(get(ok_url)))
    false
  } catch {
    ClientError::Io(message) =>
      message == "one-shot HTTPS HTTP/2 does not send stored cookies"
    _ => false
  }
  assert_true(cookie_refused)
  for client in [Client::new().tls_no_verify(), Client::new().tls_root("")] {
    let refused = try {
      ignore(client.send_https2(get(ok_url)))
      false
    } catch {
      ClientError::Connect(message) =>
        message == "HTTPS HTTP/2 requires verified TLS trust"
      _ => false
    }
    assert_true(refused)
  }
}
