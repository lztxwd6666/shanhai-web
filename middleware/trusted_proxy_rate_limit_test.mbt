///|
fn rate_proxy_request(peer : String, forwarded_for : String) -> @web.Request {
  let headers = @http.Headers::new()
  headers.add("X-Forwarded-For", forwarded_for)
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  req.extensions().set(@web.PEER_ADDR_KEY, peer)
  req
}

///|
async test "trusted proxy client_addr is the rate-limit key and ignores spoofing" {
  guard TokenBucketStore::new(max_entries=16, capacity=1UL, interval=60UL)
    is Some(store) else {
    fail("valid rate-limit store")
  }
  let proxy_layer = match
    trusted_proxy(config=TrustedProxyConfig::new(proxies=["127.0.0.1"])) {
    Some(layer) => layer
    None => fail("trusted proxy config")
  }
  let app = @web.App::new()
    .wrap(proxy_layer)
    .wrap(
      rate_limit_store(
        store~,
        key=req => req.client_addr().unwrap_or("missing"),
        now=() => 0UL,
      ),
    )
    .try_get("/", _ => @web.Response::text("ok"))
  // Trusted peer: the forwarded client address selects the bucket.
  assert_eq(
    app
    .handle(rate_proxy_request("127.0.0.1:4000", "203.0.113.7"))
    .inner()
    .status().code,
    200,
  )
  assert_eq(
    app
    .handle(rate_proxy_request("127.0.0.1:4000", "203.0.113.7"))
    .inner()
    .status().code,
    429,
  )
  // A different forwarded client has its own bucket.
  assert_eq(
    app
    .handle(rate_proxy_request("127.0.0.1:4000", "203.0.113.8"))
    .inner()
    .status().code,
    200,
  )
  // An untrusted direct peer cannot spoof client A's exhausted bucket by
  // sending X-Forwarded-For: its bucket is keyed by the socket peer address.
  assert_eq(
    app
    .handle(rate_proxy_request("198.51.100.5:4000", "203.0.113.7"))
    .inner()
    .status().code,
    200,
  )
  assert_eq(
    app
    .handle(rate_proxy_request("198.51.100.5:4000", "203.0.113.7"))
    .inner()
    .status().code,
    429,
  )
}
