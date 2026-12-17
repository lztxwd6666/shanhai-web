///|
test "forward GET writes absolute form and exactly one destination Host" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let buffer = @buffer.Buffer()
  let route = proxy.write_head(
    buffer,
    Get,
    "http://catalog.test:8080?genre=fiction/history#top",
  )
  assert_eq(route.proxy_authority, "relay.test:3128")
  assert_eq(route.host, "catalog.test:8080")
  assert_eq(
    buffer.to_bytes(),
    b"GET http://catalog.test:8080/?genre=fiction/history HTTP/1.1\r\nHost: catalog.test:8080\r\n\r\n",
  )
}

///|
test "forward HEAD keeps the bracketed destination authority in both wire fields" {
  let proxy = HttpForwardProxy::parse("http://relay.test")
  let buffer = @buffer.Buffer()
  ignore(proxy.write_head(buffer, Head, "http://[2001:db8::5]:8080/index"))
  assert_eq(
    buffer.to_bytes(),
    b"HEAD http://[2001:db8::5]:8080/index HTTP/1.1\r\nHost: [2001:db8::5]:8080\r\n\r\n",
  )
}

///|
test "forward writer allows the exact head limit and rejects a longer head without appending" {
  let proxy = HttpForwardProxy::parse("http://relay.test")
  let buffer = @buffer.Buffer()
  let base = "http://catalog.test/"
  let empty = b"GET http://catalog.test/ HTTP/1.1\r\nHost: catalog.test\r\n\r\n"
  let max_head = @http.default_limits.head
  let target = base + "x".repeat(max_head - empty.length())
  ignore(proxy.write_head(buffer, Get, target))
  let before = buffer.to_bytes()
  assert_eq(before.length(), max_head)
  let rejected = try {
    ignore(proxy.write_head(buffer, Get, target + "x"))
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(buffer.to_bytes(), before)
}

///|
test "forward writer rejects an unsupported destination without appending" {
  let proxy = HttpForwardProxy::parse("http://relay.test")
  let buffer = @buffer.Buffer()
  buffer.write_bytesview(b"unchanged")
  let rejected = try {
    ignore(proxy.write_head(buffer, Get, "https://catalog.test/"))
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(buffer.to_bytes(), b"unchanged")
}
