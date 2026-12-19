///|
test "proxy_auth encodes HTTP Basic and rejects control characters" {
  let client = Client::new().proxy_auth("ada", "s3:cret") catch {
    _ => fail("valid proxy credentials")
  }
  let expected = "Basic " +
    @base64.encode(@utf8.encode("ada:s3:cret"), padding=true)
  assert_eq(client.proxy_auth, Some(expected))
  for
    (username, password) in [
      ("bad\r\nname", "pass"),
      ("user", "bad\npass"),
      ("us:er", "pass"),
      ("user\u{007f}", "pass"),
    ] {
    let rejected = try {
      ignore(Client::new().proxy_auth(username, password))
      false
    } catch {
      ClientError::BadUrl(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "CONNECT request includes proxy authorization only when configured" {
  let origin = Url::parse("https://catalog.test:443/")
  let plain = https_proxy_connect_request(origin, None) catch {
    _ => fail("plain CONNECT")
  }
  assert_eq(
    plain,
    @utf8.encode(
      "CONNECT catalog.test:443 HTTP/1.1\r\nHost: catalog.test:443\r\n\r\n",
    ),
  )
  let authorized = https_proxy_connect_request(origin, Some("Basic dGVzdA==")) catch {
    _ => fail("authorized CONNECT")
  }
  let authorized_text = @utf8.decode_lossy(authorized)
  assert_true(
    authorized_text.contains("Proxy-Authorization: Basic dGVzdA==\r\n"),
    msg=authorized_text,
  )
  let refused = try {
    ignore(
      read_https2_connect_response(_ => {
        Some(b"HTTP/1.1 407 Proxy Authentication Required\r\n\r\n")
      }),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(refused)
}

///|
test "forward proxy head carries authorization without changing the origin target" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128") catch {
    _ => fail("proxy parse")
  }
  let buf = @buffer.Buffer()
  let route = proxy.write_head_with_auth(
    buf,
    Get,
    "http://origin.test/books",
    Some("Basic dGVzdA=="),
  ) catch {
    _ => fail("forward head")
  }
  assert_eq(route.host, "origin.test")
  assert_eq(route.target, "http://origin.test/books")
  let text = @utf8.decode_lossy(buf.to_bytes())
  assert_true(text.has_prefix("GET http://origin.test/books HTTP/1.1\r\n"))
  assert_true(
    text.contains("Proxy-Authorization: Basic dGVzdA==\r\n"),
    msg=text,
  )
  let plain = @buffer.Buffer()
  ignore(
    proxy.write_head(plain, Get, "http://origin.test/books") catch {
      _ => fail("plain forward head")
    },
  )
  assert_false(
    @utf8.decode_lossy(plain.to_bytes()).contains("Proxy-Authorization"),
  )
}
