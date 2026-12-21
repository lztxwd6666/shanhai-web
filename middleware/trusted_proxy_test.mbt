///|
fn proxy_request(
  peer : String,
  headers : Array[(String, String)],
) -> @web.Request {
  let h = @http.Headers::new()
  for pair in headers {
    h.add(pair.0, pair.1)
  }
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  req.extensions().set(@web.PEER_ADDR_KEY, peer)
  req
}

///|
async fn proxy_observation(
  config : TrustedProxyConfig,
  peer : String,
  headers : Array[(String, String)],
) -> String {
  let layer = match trusted_proxy(config~) {
    Some(layer) => layer
    None => fail("trusted proxy config")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/", req => {
      let client = req.client_addr().unwrap_or("")
      let raw_peer = req.peer_addr().unwrap_or("")
      let proto = req.client_proto().unwrap_or("")
      let host = req.client_host().unwrap_or("")
      @web.Response::text(client + "|" + raw_peer + "|" + proto + "|" + host)
    })
  let response = app.handle(proxy_request(peer, headers))
  @utf8.decode_lossy(response.inner().body().bytes_of())
}

///|
async test "forwarding headers are ignored without an explicit trusted proxy" {
  let req = proxy_request("198.51.100.5:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
    ("X-Forwarded-Proto", "https"),
    ("X-Forwarded-Host", "catalog.example"),
  ])
  assert_eq(req.client_addr(), Some("198.51.100.5:4000"))
  assert_eq(req.peer_addr(), Some("198.51.100.5:4000"))
  assert_eq(req.client_proto(), None)
  assert_eq(req.client_host(), None)
}

///|
async test "an untrusted peer cannot spoof X-Forwarded headers" {
  let config = TrustedProxyConfig::new(proxies=["127.0.0.1"])
    .forwarded_proto(true)
    .forwarded_host(true)
  let observed = proxy_observation(config, "198.51.100.5:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
    ("X-Forwarded-Proto", "https"),
    ("X-Forwarded-Host", "catalog.example"),
  ])
  assert_eq(observed, "198.51.100.5:4000|198.51.100.5:4000||")
}

///|
async test "a trusted IPv4 peer resolves one or many forwarded hops" {
  let config = TrustedProxyConfig::new(proxies=["127.0.0.1", "10.0.0.0/8"])
  let single = proxy_observation(config, "127.0.0.1:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
  ])
  assert_eq(single, "203.0.113.7|127.0.0.1:4000||")
  let multi = proxy_observation(config, "127.0.0.1:4000", [
    ("X-Forwarded-For", "203.0.113.7, 10.0.0.4, 10.0.0.9"),
  ])
  assert_eq(multi, "203.0.113.7|127.0.0.1:4000||")
  let cidr_peer = proxy_observation(config, "10.20.30.40:1234", [
    ("X-Forwarded-For", "203.0.113.8"),
  ])
  assert_eq(cidr_peer, "203.0.113.8|10.20.30.40:1234||")
}

///|
async test "IPv6 peers, CIDR proxies, and forwarded tokens are supported" {
  let config = TrustedProxyConfig::new(proxies=["::1", "2001:db8::/32"])
  let single = proxy_observation(config, "[::1]:4000", [
    ("X-Forwarded-For", "2001:db8::7"),
  ])
  assert_eq(single, "2001:db8::7|[::1]:4000||")
  let bracketed = proxy_observation(config, "[::1]:4000", [
    ("X-Forwarded-For", "203.0.113.7, [2001:db8::5]:4711"),
  ])
  assert_eq(bracketed, "203.0.113.7|[::1]:4000||")
  let ported = proxy_observation(config, "[::1]:4000", [
    ("X-Forwarded-For", "203.0.113.7:8080"),
  ])
  assert_eq(ported, "203.0.113.7|[::1]:4000||")
}

///|
async test "RFC 7239 Forwarded takes precedence and carries proto and host" {
  let config = TrustedProxyConfig::new(proxies=["127.0.0.1", "10.0.0.2"])
    .forwarded_proto(true)
    .forwarded_host(true)
  let observed = proxy_observation(config, "127.0.0.1:4000", [
    (
      "Forwarded", "for=\"[2001:db8:cafe::17]:4711\";proto=https;host=Example.COM",
    ),
    ("X-Forwarded-For", "198.51.100.99"),
  ])
  assert_eq(observed, "2001:db8:cafe::17|127.0.0.1:4000|https|example.com")
  let multi = proxy_observation(config, "127.0.0.1:4000", [
    ("Forwarded", "for=203.0.113.7;proto=http, for=10.0.0.2;proto=https"),
  ])
  assert_eq(multi, "203.0.113.7|127.0.0.1:4000|http|")
}

///|
async test "X-Forwarded-Proto and Host require explicit opt-in" {
  let without = TrustedProxyConfig::new(proxies=["127.0.0.1"])
  let ignored = proxy_observation(without, "127.0.0.1:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
    ("X-Forwarded-Proto", "https"),
    ("X-Forwarded-Host", "catalog.example"),
  ])
  assert_eq(ignored, "203.0.113.7|127.0.0.1:4000||")
  let config = without.forwarded_proto(true).forwarded_host(true)
  let enabled = proxy_observation(config, "127.0.0.1:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
    ("X-Forwarded-Proto", "HTTPS"),
    ("X-Forwarded-Host", "Catalog.Example:8443"),
  ])
  assert_eq(enabled, "203.0.113.7|127.0.0.1:4000|https|catalog.example")
  let malformed = proxy_observation(config, "127.0.0.1:4000", [
    ("X-Forwarded-For", "203.0.113.7"),
    ("X-Forwarded-Proto", "https bad"),
    ("X-Forwarded-Host", "bad host"),
  ])
  assert_eq(malformed, "203.0.113.7|127.0.0.1:4000||")
}

///|
async test "malformed or overlong forwarding headers are ignored" {
  let config = TrustedProxyConfig::new(proxies=["127.0.0.1"])
  for
    headers in [
      [("X-Forwarded-For", "203.0.113.7,, 10.0.0.1")],
      [("X-Forwarded-For", "unknown")],
      [("X-Forwarded-For", "999.1.1.1")],
      [("X-Forwarded-For", "203.0.113.7:99999")],
      [("X-Forwarded-For", "203.0.113.7, not-an-ip")],
      [("Forwarded", "for=unknown")],
      [("Forwarded", "for=\"203.0.113.7")],
      [("Forwarded", "proto=https")],
      [("X-Forwarded-For", "203.0.113.7," + "1.1.1.1,".repeat(40))],
    ] {
    let observed = proxy_observation(config, "127.0.0.1:4000", headers)
    assert_eq(observed, "127.0.0.1:4000|127.0.0.1:4000||")
  }
  let big = "203.0.113.7, " + "10.0.0.1, ".repeat(1000)
  let observed = proxy_observation(config, "127.0.0.1:4000", [
    ("X-Forwarded-For", big),
  ])
  assert_eq(observed, "127.0.0.1:4000|127.0.0.1:4000||")
}

///|
async test "invalid trusted proxy configuration returns None" {
  assert_true(
    trusted_proxy(config=TrustedProxyConfig::new(proxies=[])) is Some(_),
  )
  for
    bad in [
      "not-an-ip", "999.1.1.1", "10.0.0.0/33", "2001:db8::1/129", "10.0.0.0/",
    ] {
    assert_true(
      trusted_proxy(config=TrustedProxyConfig::new(proxies=[bad])) is None,
    )
  }
}
