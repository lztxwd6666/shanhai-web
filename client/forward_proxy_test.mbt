///|
test "forward route keeps the proxy and destination authorities separate" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let route = proxy.plan("http://catalog.test?filter=fiction/history#top")
  assert_eq(route.proxy_authority, "relay.test:3128")
  assert_eq(route.host, "catalog.test")
  assert_eq(route.target, "http://catalog.test/?filter=fiction/history")
}

///|
test "forward route retains bracketed authorities and an explicit destination port" {
  let proxy = HttpForwardProxy::parse("HTTP://[2001:db8::1]:80/")
  let route = proxy.plan("http://[2001:db8::2]:8080/new%20titles")
  assert_eq(route.proxy_authority, "[2001:db8::1]")
  assert_eq(route.host, "[2001:db8::2]:8080")
  assert_eq(route.target, "http://[2001:db8::2]:8080/new%20titles")
}

///|
test "forward proxy config requires a plain HTTP authority without extra URL data" {
  for
    endpoint in [
      "https://relay.test", "http://relay.test/config", "http://relay.test?profile=local",
      "http://relay.test#settings", "http://profile@relay.test", "http://relay.test:0",
      "http://relay.test:65536",
    ] {
    let rejected = try {
      ignore(HttpForwardProxy::parse(endpoint))
      false
    } catch {
      ClientError::BadUrl(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "forward route refuses HTTPS and invalid plain HTTP destinations" {
  let proxy = HttpForwardProxy::parse("http://relay.test")
  for
    destination in [
      "https://catalog.test/", "http://catalog.test:0/", "http://catalog.test:65536/",
      "http://catalog.test/new titles",
    ] {
    let rejected = try {
      ignore(proxy.plan(destination))
      false
    } catch {
      ClientError::BadUrl(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}
