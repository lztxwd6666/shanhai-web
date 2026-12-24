///|
fn ip_limit_request(peer : String?, forwarded : String?) -> @web.Request {
  let headers = @http.Headers::new()
  if forwarded is Some(address) {
    headers.add("X-Forwarded-For", address)
  }
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/report",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  if peer is Some(address) {
    req.extensions().set(@web.PEER_ADDR_KEY, address)
  }
  req
}

///|
async test "client IP quota groups numeric addresses without source ports" {
  guard TokenBucketStore::new(max_entries=4, capacity=2UL, interval=10UL)
    is Some(store) else {
    fail("invalid fixture store")
  }
  guard trusted_proxy(config=TrustedProxyConfig::new(proxies=["127.0.0.1"]))
    is Some(proxy) else {
    fail("invalid fixture proxy")
  }
  let mut clock_reads = 0
  let mut handled = 0
  let app = @web.App::new()
    .wrap(proxy)
    .wrap(
      rate_limit_client_ip(store~, now=() => {
        clock_reads += 1
        100UL
      }),
    )
    .try_get("/report", req => {
      handled += 1
      @web.Response::text(req.peer_addr().unwrap_or("missing peer"))
    })
  // Each pair is two legitimate requests from the same numeric IP. The raw
  // transport peer still belongs to the application, including its port.
  let peers : Array[(String, String?)] = [
    ("192.0.2.7:31001", None),
    ("192.0.2.7:31002", None),
    ("[2001:db8::2]:31003", None),
    ("127.0.0.1:31004", Some("2001:0DB8:0:0:0:0:0:2")),
    ("192.0.2.8:31005", None),
    ("127.0.0.1:31006", Some("192.0.2.8")),
    ("[::ffff:192.0.2.7]:31007", None),
    ("[0:0:0:0:0:ffff:c000:207]:31008", None),
  ]
  for n, (peer, forwarded) in peers {
    let response = app.handle(ip_limit_request(Some(peer), forwarded)).inner()
    assert_eq(response.status().code, 200, msg=n.to_string())
    assert_eq(@utf8.decode_lossy(response.body().bytes_of()), peer)
  }
  assert_eq(handled, 8)
  assert_eq(clock_reads, 8)
  assert_eq(store.reclaim_full(now=110UL), 0)
  assert_eq(store.reclaim_full(now=120UL), 4)
}

///|
async test "client IP quota requires a known numeric address before reading the clock" {
  guard TokenBucketStore::new(max_entries=1, capacity=1UL, interval=10UL)
    is Some(store) else {
    fail("invalid fixture store")
  }
  let mut clock_reads = 0
  let app = @web.App::new()
    .wrap(
      rate_limit_client_ip(store~, now=() => {
        clock_reads += 1
        100UL
      }),
    )
    .try_get("/report", _ => @web.Response::text("ok"))
  // A header is not trusted client metadata. Transports need not report a
  // peer at all (for example, an in-memory transport).
  for peer in [None, Some("not-an-address")] {
    let response = app.handle(ip_limit_request(peer, Some("192.0.2.7"))).inner()
    assert_eq(response.status().code, 403)
    assert_eq(response.headers().get("Retry-After"), None)
  }
  assert_eq(clock_reads, 0)
  assert_eq(store.reclaim_full(now=120UL), 0)
}
